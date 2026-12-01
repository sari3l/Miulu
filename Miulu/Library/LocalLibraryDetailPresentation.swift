import Foundation
import Observation
import SwiftData

@MainActor @Observable
final class LocalLibraryDetailPresentation {
    struct Key: Hashable {
        let context: ObjectIdentifier
        let id: UUID
        let includesAlbums: Bool
        let isArtist: Bool
        let sourceRevision: UUID
        let revision: UInt64
    }
    private(set) var artist: Artist?
    private(set) var album: Album?
    private(set) var tracks: [Track] = []
    private(set) var fullAlbums: [MusicAlbumSnapshot] = []
    private(set) var snapshotID = UUID()
    private(set) var albums: [Album] = []
    private(set) var albumQueues: [UUID: [Track]] = [:]
    private(set) var revision: UInt64 = 0
    @ObservationIgnored private var loadedKey: Key?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var cancelWork: (() -> Void)?
    @ObservationIgnored private(set) var buildCount = 0

    func key(artistID: UUID, includesAlbums: Bool, context: ModelContext) -> Key {
        .init(context: ObjectIdentifier(context), id: artistID, includesAlbums: includesAlbums, isArtist: true,
            sourceRevision: LibraryReadStore.shared(in: context).snapshot.revision, revision: revision)
    }
    func key(albumID: UUID, context: ModelContext) -> Key {
        .init(context: ObjectIdentifier(context), id: albumID, includesAlbums: false, isArtist: false,
            sourceRevision: LibraryReadStore.shared(in: context).snapshot.revision, revision: revision)
    }
    func load(artistID: UUID, includesAlbums: Bool, context: ModelContext) async {
        await load(key: key(artistID: artistID, includesAlbums: includesAlbums, context: context), context: context)
    }
    func load(albumID: UUID, context: ModelContext) async {
        await load(key: key(albumID: albumID, context: context), context: context)
    }

    private func load(key: Key, context: ModelContext) async {
        guard !Task.isCancelled else { return }
        cancelWork?(); cancelWork = nil
        generation = UUID()
        guard key != loadedKey else { return }
        let store = LibraryReadStore.shared(in: context)
        let snapshot = store.snapshot
        let token = UUID(); generation = token
        let id = key.id, isArtist = key.isArtist, includesAlbums = key.includesAlbums
        let work = Task.detached(priority: .userInitiated) {
            func ordered(_ ids: [UUID], artistOrder: Bool) -> [UUID] {
                ids.compactMap { snapshot.tracksByID[$0] }.sorted {
                    if artistOrder, $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
                    if !artistOrder {
                        if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                        if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                    }
                    let result = $0.title.localizedStandardCompare($1.title)
                    return result == .orderedSame ? $0.localID.uuidString < $1.localID.uuidString : result == .orderedAscending
                }.map(\.localID)
            }
            try Task.checkCancellation()
            let artist = isArtist ? snapshot.resolve(.artist, id: id).flatMap { snapshot.artistsByID[$0] } : nil
            let album = isArtist ? nil : snapshot.resolve(.album, id: id).flatMap { snapshot.albumsByID[$0] }
            let tracks = ordered(artist?.trackIDs ?? album?.trackIDs ?? [], artistOrder: isArtist)
            let albums = includesAlbums ? (artist?.albumIDs ?? []).compactMap { snapshot.albumsByID[$0] }.sorted {
                if $0.releaseDate != $1.releaseDate { return ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            } : []
            var queues: [UUID: [UUID]] = [:]
            for album in albums {
                try Task.checkCancellation()
                queues[album.localID] = ordered(album.trackIDs, artistOrder: false)
            }
            return (artist, album, tracks, albums, queues)
        }
        cancelWork = { work.cancel() }
        defer { if generation == token { cancelWork = nil } }
        do {
            let (artist, album, trackIDs, albumValues, queueIDs) = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            var projections: [UUID: Track] = [:], tracks: [Track] = [], albums: [Album] = [], queues: [UUID: [Track]] = [:]
            var budget = LibraryBrowseBudget()
            func current() -> Bool {
                !Task.isCancelled && generation == token && store.snapshot.revision == snapshot.revision
            }
            for id in trackIDs {
                guard current() else { return }
                if let track = snapshot.displayTrack(id: id) { projections[id] = track; tracks.append(track) }
                try await budget.checkpoint()
            }
            for value in albumValues {
                guard current() else { return }
                albums.append(value.projection(in: snapshot))
                var queue: [Track] = []
                for id in queueIDs[value.localID, default: []] {
                    guard current() else { return }
                    if let track = projections[id] ?? snapshot.displayTrack(id: id) { projections[id] = track; queue.append(track) }
                    try await budget.checkpoint()
                }
                queues[value.localID] = queue
            }
            guard current() else { return }
            self.artist = artist?.projection(in: snapshot); self.album = album?.projection(in: snapshot)
            self.fullAlbums = album.map { album in
                album.providerIDs.map { endpoint in
                    MusicAlbumSnapshot(source: endpoint.source, providerID: endpoint.providerID,
                        title: album.title, artworkURL: album.artworkURL, releaseDate: album.releaseDate)
                }
            } ?? []
            self.tracks = tracks; self.albums = albums; albumQueues = queues
            snapshotID = UUID(); loadedKey = key; buildCount += 1
        } catch { }
    }

    func invalidateAfterExternalCommit() {
        generation = UUID(); cancelWork?(); cancelWork = nil; loadedKey = nil; revision &+= 1
    }
}
