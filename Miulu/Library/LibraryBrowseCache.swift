import Foundation
import Observation
import SwiftData

/// Builds its index from immutable read values. Recent playback does not rebuild
/// saved-library projections; changed counters replace only their display rows.
@MainActor @Observable
final class LibraryBrowseCache {
    nonisolated struct SourceSignature: Hashable, Sendable {
        let content: Int
        let statistics: Int
        init(_ snapshot: LibraryReadSnapshot) {
            content = snapshot.savedLibraryContentSignature
            statistics = snapshot.savedLibraryStatisticsSignature
        }
    }
    private(set) var revision: UInt64 = 0
    @ObservationIgnored private(set) var version: UInt64 = 0
    @ObservationIgnored private(set) var index: LibraryBrowseIndex?
    @ObservationIgnored private(set) var tracks: [String: Track] = [:]
    @ObservationIgnored private(set) var artistRecords: [String: LibraryArtistValue] = [:]
    @ObservationIgnored private(set) var albumRecords: [String: LibraryAlbumValue] = [:]
    @ObservationIgnored private var selectedEntries: [String: LibraryEntryValue] = [:]
    @ObservationIgnored private weak var context: ModelContext?
    @ObservationIgnored private var source: SourceSignature?
    @ObservationIgnored private var externalObservation: LibraryExternalCommitObservation?
    @ObservationIgnored private var flight: Flight?
    @ObservationIgnored private(set) var buildCount = 0

    private final class Flight {
        let id = UUID()
        let source: SourceSignature
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
        init(source: SourceSignature) { self.source = source }
    }

    func isCurrent(in context: ModelContext) -> Bool {
        self.context === context && index != nil
            && source == SourceSignature(LibraryReadStore.shared(in: context).snapshot)
    }

    func load(in context: ModelContext) async -> Bool {
        let store = LibraryReadStore.shared(in: context)
        let snapshot = store.snapshot
        let signature = SourceSignature(snapshot)
        if self.context !== context {
            invalidateAfterExternalCommit()
            self.context = context
            externalObservation = LibraryExternalCommitObservation(context: context) { [weak self, weak store] in
                guard let store else { return }
                self?.receivePublication(store.snapshot)
            }
        }
        guard !Task.isCancelled else { return false }
        if source == signature, index != nil { return true }
        if let flight, flight.source != signature { stopFlight() }
        if flight == nil {
            let request = Flight(source: signature)
            flight = request
            if let index, source?.content == signature.content {
                request.task = Task { [weak self] in
                    await self?.refreshStatistics(snapshot, index: index, in: context, request: request)
                }
            } else {
                request.task = Task { [weak self] in await self?.build(snapshot, in: context, request: request) }
            }
        }
        guard let request = flight else { return false }
        let waiterID = UUID(), requestID = request.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    if request.waiters.isEmpty { stopFlight() }
                } else { request.waiters[waiterID] = continuation }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(waiterID, requestID: requestID) }
        }
    }

    /// Explicit invalidation is also used when the owning context changes. Keep
    /// safe display values alive until replacement to avoid an O(library) release
    /// inside the synchronous commit notification.
    func invalidateAfterExternalCommit() {
        stopFlight()
        source = nil; index = nil
        version &+= 1; revision &+= 1
    }

    private func receivePublication(_ snapshot: LibraryReadSnapshot) {
        let signature = SourceSignature(snapshot)
        if let flight, flight.source != signature { stopFlight() }
        guard source != signature else { return }
        if source?.content != signature.content {
            source = nil; index = nil
            version &+= 1
        }
        revision &+= 1
    }

    private func build(_ snapshot: LibraryReadSnapshot, in context: ModelContext, request: Flight) async {
        let store = LibraryReadStore.shared(in: context)
        do {
            let worker = Task.detached(priority: .userInitiated) {
                let selection = try LibraryReadDerivation.library(snapshot)
                let index = try LibraryBrowseIndex(selection.values)
                let artists = Dictionary(snapshot.artists.map { ($0.localID.uuidString, $0) }, uniquingKeysWith: { _, last in last })
                var albums = Dictionary(snapshot.albums.map { ($0.localID.uuidString, $0) }, uniquingKeysWith: { _, last in last })
                for album in snapshot.albums where album.matchKey.hasPrefix("library-group:") {
                    albums[String(album.matchKey.dropFirst("library-group:".count))] = album
                }
                return (selection, index, artists, albums)
            }
            let (selection, index, artists, albums) = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            var display: [String: Track] = [:]
            var budget = LibraryBrowseBudget()
            for (id, entry) in selection.entries {
                try Task.checkCancellation()
                guard flight === request, SourceSignature(store.snapshot) == request.source else {
                    finish(request, success: false); return
                }
                if let track = entry.resolvedTrack(in: snapshot) { display[id] = track }
                try await budget.checkpoint()
            }
            guard !Task.isCancelled, flight === request, self.context === context,
                  SourceSignature(store.snapshot) == request.source else {
                finish(request, success: false); return
            }
            tracks = display; artistRecords = artists; albumRecords = albums
            selectedEntries = selection.entries
            self.index = index; source = request.source
            version &+= 1; buildCount += 1
            finish(request, success: true)
        } catch { finish(request, success: false) }
    }

    private func refreshStatistics(_ snapshot: LibraryReadSnapshot, index: LibraryBrowseIndex,
                                   in context: ModelContext, request: Flight) async {
        let store = LibraryReadStore.shared(in: context)
        let entries = selectedEntries
        do {
            let worker = Task.detached(priority: .userInitiated) {
                var changed: [String: Int] = [:]
                for (offset, pair) in index.tracks.enumerated() {
                    if offset.isMultiple(of: 64) { try Task.checkCancellation() }
                    if let value = snapshot.tracksByID[pair.value.modelID], value.playCount != pair.value.plays {
                        changed[pair.key] = value.playCount
                    }
                }
                return (try index.updatingPlayCounts(changed), Array(changed.keys))
            }
            let (updatedIndex, changed) = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            var replacements: [(String, Track)] = [], budget = LibraryBrowseBudget()
            for id in changed {
                guard !Task.isCancelled, flight === request, SourceSignature(store.snapshot) == request.source else {
                    finish(request, success: false); return
                }
                if let entry = entries[id], let track = entry.resolvedTrack(in: snapshot) { replacements.append((id, track)) }
                try await budget.checkpoint()
            }
            guard !Task.isCancelled, flight === request, self.context === context,
                  SourceSignature(store.snapshot) == request.source else {
                finish(request, success: false); return
            }
            // Old snapshots retain their old Track objects and old counter values.
            for (id, track) in replacements { tracks[id] = track }
            self.index = updatedIndex; source = request.source
            version &+= 1
            finish(request, success: true)
        } catch { finish(request, success: false) }
    }

    private func cancel(_ waiter: UUID, requestID: UUID) {
        guard let request = flight, request.id == requestID else { return }
        request.waiters.removeValue(forKey: waiter)?.resume(returning: false)
        if request.waiters.isEmpty { stopFlight() }
    }
    private func stopFlight() {
        guard let request = flight else { return }
        request.task?.cancel()
        finish(request, success: false)
    }
    private func finish(_ request: Flight, success: Bool) {
        guard flight === request else { return }
        flight = nil
        let waiters = request.waiters.values
        request.waiters = [:]
        for waiter in waiters { waiter.resume(returning: success) }
    }
}
