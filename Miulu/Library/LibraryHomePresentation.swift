import Foundation
import Observation
import SwiftData

nonisolated struct LibraryHomeAlbum: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let artistName: String
    let artworkURL: String?
    let addedAt: Date
}

@MainActor @Observable
final class LibraryHomePresentation {
    struct Request: Hashable {
        let context: ObjectIdentifier
        let query: String
        let sourceRevision: Int
        let revision: UInt64
    }
    private(set) var albums: [LibraryHomeAlbum] = []
    private(set) var revision: UInt64 = 0
    private struct Source: Equatable {
        let context: ObjectIdentifier
        let content: Int
        let revision: UInt64
    }
    @ObservationIgnored private var labels: [LibraryHomeAlbum] = []
    @ObservationIgnored private var labelsSource: Source?
    @ObservationIgnored private var loaded: Request?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var cancelWork: (() -> Void)?
    @ObservationIgnored private(set) var buildCount = 0

    func request(query: String, context: ModelContext) -> Request {
        Request(context: ObjectIdentifier(context), query: query,
            sourceRevision: LibraryReadStore.shared(in: context).snapshot.savedLibraryContentSignature, revision: revision)
    }

    func load(in context: ModelContext, query: String = "") async {
        let store = LibraryReadStore.shared(in: context)
        let snapshot = store.snapshot
        let key = request(query: query, context: context)
        guard !Task.isCancelled else { return }
        cancelWork?(); cancelWork = nil
        let token = UUID(); generation = token
        guard key != loaded else { return }
        let source = Source(context: key.context, content: key.sourceRevision, revision: key.revision)
        let reusableLabels = labelsSource == source ? labels : nil
        let work = Task.detached(priority: .userInitiated) {
            func matching(_ values: [LibraryHomeAlbum]) throws -> [LibraryHomeAlbum] {
                try Task.checkCancellation()
                return Array(values.lazy.filter { query.isEmpty || $0.title.localizedStandardContains(query) }.prefix(8))
            }
            if let reusableLabels { return (try matching(reusableLabels), reusableLabels, false) }
            let selection = try LibraryReadDerivation.preferredEntries(snapshot)
            var groups: [String: (track: LibraryTrackValue, value: LibraryHomeAlbum)] = [:]
            func precedes(_ lhs: LibraryTrackValue, _ rhs: LibraryTrackValue) -> Bool {
                if lhs.discNumber != rhs.discNumber { return lhs.discNumber < rhs.discNumber }
                if lhs.trackNumber != rhs.trackNumber { return lhs.trackNumber < rhs.trackNumber }
                let order = lhs.title.localizedStandardCompare(rhs.title)
                return order == .orderedSame ? lhs.localID.uuidString < rhs.localID.uuidString : order == .orderedAscending
            }
            for (recordingID, entry) in selection.entries {
                try Task.checkCancellation()
                guard let id = UUID(uuidString: recordingID), let track = snapshot.tracksByID[id] else { continue }
                let source = (entry.providerReference ?? track.providerReferences.first)?.id.source ?? .mock
                let album = track.albumID.flatMap { snapshot.albumsByID[$0] }
                let artist = LibraryReadDerivation.artistName(track, in: snapshot)
                let groupID = album?.localID.uuidString ?? "\(source.rawValue):album-name:\(track.albumName):\(artist)"
                let date = max(selection.dates[recordingID] ?? .distantPast, groups[groupID]?.value.addedAt ?? .distantPast)
                let value: LibraryHomeAlbum
                if let old = groups[groupID], !precedes(track, old.track) {
                    value = .init(id: groupID, title: old.value.title, artistName: old.value.artistName,
                        artworkURL: old.value.artworkURL, addedAt: date)
                    groups[groupID] = (old.track, value)
                } else {
                    value = .init(id: groupID, title: album?.title ?? (track.albumName.isEmpty ? "未知专辑" : track.albumName),
                        artistName: MusicDisplayText.simplified(album?.artistID.flatMap { snapshot.artistsByID[$0]?.name } ?? artist),
                        artworkURL: album?.artworkURL ?? track.artworkURL, addedAt: date)
                    groups[groupID] = (track, value)
                }
            }
            let unsortedLabels: [LibraryHomeAlbum] = groups.values.map { $0.value }
            let labels: [LibraryHomeAlbum] = unsortedLabels.sorted { lhs, rhs in
                if lhs.addedAt == rhs.addedAt { return lhs.id < rhs.id }
                return lhs.addedAt > rhs.addedAt
            }
            return (try matching(labels), labels, true)
        }
        cancelWork = { work.cancel() }
        defer { if generation == token { cancelWork = nil } }
        do {
            let (value, labels, rebuilt) = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, generation == token, store.snapshot.savedLibraryContentSignature == snapshot.savedLibraryContentSignature else { return }
            self.labels = labels; labelsSource = source
            albums = value; loaded = key
            if rebuilt { buildCount += 1 }
        } catch { }
    }

    func invalidateAfterExternalCommit() {
        generation = UUID(); cancelWork?(); cancelWork = nil; loaded = nil; labelsSource = nil; revision &+= 1
    }
}
