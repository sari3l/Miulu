import Foundation
import SwiftData

@MainActor
struct CarPlayLibrarySnapshot {
    var tracks: [Track] = []
    var favorites: [Track] = []
    var recent: [Track] = []
    var playlists: [LibraryPlaylistValue] = []
    var playlistCards: [UUID: CarPlayPlaylistCard] = [:]

    init() { }
    init(entries: [LibraryEntryValue], playlists: [LibraryPlaylistValue]) {
        // Initial disconnected state only; populated snapshots use the DTO cache.
        self.playlists = playlists
    }
    init(tracks: [Track], favorites: [Track], recent: [Track], playlists: [LibraryPlaylistValue],
         playlistCards: [UUID: CarPlayPlaylistCard]) {
        self.tracks = tracks; self.favorites = favorites; self.recent = recent
        self.playlists = playlists; self.playlistCards = playlistCards
    }
}

nonisolated struct CarPlayPlaylistCard: Sendable {
    let count: Int
    let artwork: String?
}

@MainActor
final class CarPlayLibrarySnapshotCache {
    private var cached: CarPlayLibrarySnapshot?
    private weak var context: ModelContext?
    private var sourceRevision: UUID?
    private var generation = UUID()
    private var externalObservation: LibraryExternalCommitObservation?
    private var externalCommitHandler: (@MainActor () -> Void)?
    private var cancelWork: (() -> Void)?
    private(set) var buildCount = 0

    func cancel() { generation = UUID(); cancelWork?(); cancelWork = nil }
    func setExternalCommitHandler(_ handler: (@MainActor () -> Void)?) { externalCommitHandler = handler }
    func invalidateAfterExternalCommit() {
        cancel(); sourceRevision = nil
        externalCommitHandler?()
    }
    func requiresReload(after changes: CarPlayLibraryChanges, in context: ModelContext) -> Bool {
        self.context !== context || cached == nil || sourceRevision != LibraryReadStore.shared(in: context).snapshot.revision
    }

    func update(context: ModelContext, force: Bool = false) async throws -> CarPlayLibrarySnapshot? {
        let store = LibraryReadStore.shared(in: context)
        let snapshot = store.snapshot
        if self.context !== context {
            self.context = context
            externalObservation = LibraryExternalCommitObservation(context: context) { [weak self] in self?.invalidateAfterExternalCommit() }
            sourceRevision = nil
        }
        try Task.checkCancellation()
        cancel()
        if sourceRevision == snapshot.revision, let cached { return force ? cached : nil }
        let token = UUID(); generation = token
        let worker = Task.detached(priority: .userInitiated) {
            let library = try LibraryReadDerivation.preferredEntries(snapshot).entries
            let favorites = try LibraryReadDerivation.preferredEntries(snapshot, favoritesOnly: true).entries
            func sorted(_ entries: [String: LibraryEntryValue]) -> [LibraryEntryValue] {
                entries.sorted {
                    let lhs = $0.value.recordingID.flatMap { snapshot.resolve(.track, id: $0) }.flatMap { snapshot.tracksByID[$0] }
                    let rhs = $1.value.recordingID.flatMap { snapshot.resolve(.track, id: $0) }.flatMap { snapshot.tracksByID[$0] }
                    let order = (lhs?.title ?? "").localizedStandardCompare(rhs?.title ?? "")
                    return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
                }.map(\.value)
            }
            let recent = snapshot.playlists.first { $0.kind == .recentlyPlayed && $0.ownership == .local }?.orderedEntries(in: snapshot) ?? []
            let playlists = snapshot.playlists.filter { !$0.isSystemCollection }.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.localID.uuidString < $1.localID.uuidString : order == .orderedAscending
            }
            var cards: [UUID: CarPlayPlaylistCard] = [:]
            for playlist in playlists {
                try Task.checkCancellation()
                let entries = playlist.orderedEntries(in: snapshot).filter {
                    $0.recordingID.flatMap { snapshot.resolve(.track, id: $0) } != nil
                }
                cards[playlist.localID] = .init(count: entries.count,
                    artwork: playlist.pictureID ?? entries.first?.resolvedArtworkURL(in: snapshot))
            }
            return (sorted(library), sorted(favorites), recent, playlists, cards)
        }
        cancelWork = { worker.cancel() }
        defer { if generation == token { cancelWork = nil } }
        let (library, favorites, recent, playlists, cards) = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
        var projected: [UUID: Track] = [:]
        var budget = LibraryBrowseBudget()
        for entry in library + favorites + recent {
            try Task.checkCancellation()
            guard generation == token, store.snapshot.revision == snapshot.revision else { throw CancellationError() }
            if projected[entry.localID] == nil { projected[entry.localID] = entry.resolvedTrack(in: snapshot) }
            try await budget.checkpoint()
        }
        guard !Task.isCancelled, generation == token, store.snapshot.revision == snapshot.revision else { throw CancellationError() }
        let result = CarPlayLibrarySnapshot(tracks: library.compactMap { projected[$0.localID] },
            favorites: favorites.compactMap { projected[$0.localID] }, recent: recent.compactMap { projected[$0.localID] },
            playlists: playlists, playlistCards: cards)
        cached = result; sourceRevision = snapshot.revision; buildCount += 1
        return result
    }
}

/// Retained for foreground-save coalescing; read data is selected exclusively by
/// the published DTO revision, never by fetching SwiftData notification IDs.
nonisolated struct CarPlayLibraryChanges: Sendable {
    let inserted: Set<PersistentIdentifier>
    let updated: Set<PersistentIdentifier>
    let deleted: Set<PersistentIdentifier>
    let unknown: Bool
    init(_ notification: Notification) {
        let info = notification.userInfo ?? [:]
        func ids(_ key: ModelContext.NotificationKey) -> Set<PersistentIdentifier> {
            let payload = info[key] ?? info[key.rawValue]
            if let values = payload as? Set<PersistentIdentifier> { return values }
            if let values = payload as? [PersistentIdentifier] { return Set(values) }
            return []
        }
        inserted = ids(.insertedIdentifiers); updated = ids(.updatedIdentifiers); deleted = ids(.deletedIdentifiers)
        unknown = info.isEmpty
    }
}
