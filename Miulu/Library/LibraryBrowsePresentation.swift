import Foundation
import Observation
import SwiftData

struct LibraryBrowseAlbum: Identifiable {
    struct Row: Identifiable {
        let number: Int
        let track: Track
        var id: UUID { track.localID }
    }
    let group: LibraryAlbumGroup
    let value: LibraryBrowseAlbumValue
    let record: LibraryAlbumValue?
    let rows: [Row]
    let fullAlbums: [MusicAlbumSnapshot]
    let totalDuration: Double
    let trackIDs: Set<String>
    let originIDs: Set<UUID>
    var id: String { group.id }
}

struct LibraryRecentTrackGroup: Identifiable {
    let period: LibraryRecentPeriod
    let tracks: [Track]
    var id: LibraryRecentPeriod { period }
}

@MainActor @Observable
final class LibraryBrowsePresentation {
    struct Key: Hashable {
        let context: ObjectIdentifier
        let revision: UInt64
        let sourceRevision: LibraryBrowseCache.SourceSignature
        let request: LibraryBrowseRequest
    }
    private(set) var tracks: [Track] = []
    private(set) var snapshotID = UUID()
    private(set) var recentGroups: [LibraryRecentTrackGroup] = []
    private(set) var artists: [LibraryArtistGroup] = []
    private(set) var albums: [LibraryBrowseAlbum] = []
    private(set) var selectedArtist: LibraryArtistGroup?
    private(set) var isLoading = false
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private weak var context: ModelContext?
    @ObservationIgnored private var externalObservation: LibraryExternalCommitObservation?
    @ObservationIgnored private var desiredSource: LibraryBrowseCache.SourceSignature?
    @ObservationIgnored private var cancelWork: (() -> Void)?
    @ObservationIgnored private var applied: (request: LibraryBrowseRequest, version: UInt64, context: ObjectIdentifier)?

    func invalidateAfterExternalCommit() {
        generation &+= 1
        cancelWork?(); cancelWork = nil
        applied = nil
        isLoading = false
        snapshotID = UUID()
    }

    func key(cache: LibraryBrowseCache, context: ModelContext, request: LibraryBrowseRequest) -> Key {
        Key(context: ObjectIdentifier(context), revision: cache.revision,
            sourceRevision: LibraryBrowseCache.SourceSignature(LibraryReadStore.shared(in: context).snapshot), request: request)
    }

    func load(cache: LibraryBrowseCache, context: ModelContext, request: LibraryBrowseRequest) async {
        if self.context !== context {
            self.context = context
            let store = LibraryReadStore.shared(in: context)
            externalObservation = LibraryExternalCommitObservation(context: context) { [weak self, weak store] in
                guard let self, let store, self.desiredSource != LibraryBrowseCache.SourceSignature(store.snapshot) else { return }
                self.invalidateAfterExternalCommit()
            }
        }
        desiredSource = LibraryBrowseCache.SourceSignature(LibraryReadStore.shared(in: context).snapshot)
        generation &+= 1
        cancelWork?(); cancelWork = nil
        let generation = generation
        defer { if self.generation == generation { cancelWork = nil } }
        isLoading = true
        defer { if generation == self.generation { isLoading = false } }
        guard await cache.load(in: context), !Task.isCancelled, generation == self.generation,
              let index = cache.index else { return }
        let version = cache.version
        let contextID = ObjectIdentifier(context)
        if let applied, applied.request == request, applied.version == version, applied.context == contextID { return }
        let work = Task.detached(priority: .userInitiated) { try index.select(request) }
        cancelWork = { work.cancel() }
        do {
            let selection = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, generation == self.generation, cache.isCurrent(in: context) else { return }
            var budget = LibraryBrowseBudget()
            var tracks: [Track] = []
            for id in selection.tracks {
                if let track = cache.tracks[id] { tracks.append(track) }
                try await budget.checkpoint()
            }
            var recentGroups: [LibraryRecentTrackGroup] = []
            for group in selection.recentGroups {
                var groupTracks: [Track] = []
                for id in group.tracks {
                    if let track = cache.tracks[id] { groupTracks.append(track) }
                    try await budget.checkpoint()
                }
                recentGroups.append(.init(period: group.period, tracks: groupTracks))
            }
            var artists: [LibraryArtistGroup] = []
            for id in selection.artists {
                guard let value = index.artists[id] else { continue }
                var artistTracks: [Track] = []
                for trackID in index.artistTracks[id, default: []] {
                    if let track = cache.tracks[trackID] { artistTracks.append(track) }
                    try await budget.checkpoint()
                }
                artists.append(LibraryArtistGroup(id: id, name: value.name, sourceArtworkURL: value.artwork,
                    record: cache.artistRecords[id], tracks: artistTracks))
            }
            var albums: [LibraryBrowseAlbum] = []
            for (id, trackIDs) in selection.albums {
                var albumTracks: [Track] = []
                var duration: Double = 0
                var origins = Set<UUID>()
                for trackID in trackIDs {
                    if let track = cache.tracks[trackID] { albumTracks.append(track) }
                    if let value = index.tracks[trackID] {
                        duration += value.duration
                        origins.formUnion(value.album.origins)
                    }
                    try await budget.checkpoint()
                }
                guard let firstID = trackIDs.first, let value = index.tracks[firstID]?.album else { continue }
                albums.append(LibraryBrowseAlbum(group: LibraryAlbumGroup(id: id, tracks: albumTracks), value: value,
                    record: cache.albumRecords[id], rows: albumTracks.enumerated().map { .init(number: $0.offset + 1, track: $0.element) },
                    fullAlbums: selection.fullAlbums[id] ?? [], totalDuration: duration, trackIDs: Set(trackIDs), originIDs: origins))
                try await budget.checkpoint()
            }
            guard !Task.isCancelled, generation == self.generation, cache.version == version,
                  cache.isCurrent(in: context) else { return }
            self.tracks = tracks
            self.recentGroups = recentGroups
            self.artists = artists
            self.albums = albums
            selectedArtist = artists.first { $0.id == selection.selectedArtistID }
            snapshotID = UUID()
            applied = (request, version, contextID)
        } catch { /* A changed filter, model or destination replaces this work. */ }
    }
}
