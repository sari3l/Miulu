import Foundation

/// Uses saved membership, not search caches. Kept independent of CarPlay for tests.
@MainActor
struct CarPlayLibrarySnapshot {
    let tracks: [Track]
    let favorites: [Track]
    let recent: [Track]
    let playlists: [Playlist]

    init(entries: [PlaylistEntry], playlists: [Playlist]) {
        tracks = PlaylistLibrarySnapshot(entries: entries).tracks
        favorites = PlaylistLibrarySnapshot(entries: entries.filter {
            $0.playlist?.kind == .favorites
        }).tracks
        recent = playlists.first { $0.kind == .recentlyPlayed && $0.ownership == .local }?
            .orderedTracks ?? []
        self.playlists = playlists.filter { !$0.isSystemCollection }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame
                ? $0.localID.uuidString < $1.localID.uuidString : order == .orderedAscending
        }
    }
}
