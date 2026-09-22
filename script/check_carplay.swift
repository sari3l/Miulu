import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}

@main struct CarPlayProbe {
    @MainActor static func main() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Schema(ElkSchema.models), configurations: [configuration])
        let context = ModelContext(container)
        let favorites = Playlist(source: .mock, providerID: "favorites", name: "我喜欢", kind: .favorites)
        let recent = Playlist(source: .mock, providerID: "recent", name: "最近播放", kind: .recentlyPlayed)
        let local = Playlist(source: .mock, providerID: "local", name: "开车听")
        let account = Playlist(source: .qq, providerID: "account", name: "账号歌单", ownership: .account)
        let playlists = [favorites, recent, local, account]
        for playlist in playlists { context.insert(playlist) }
        func track(_ id: String) -> Track {
            Track(source: .qq, providerID: id, playbackID: id, name: id, duration: 180)
        }
        let saved = track("Saved"), historyOnly = track("History"), cached = track("Cached")
        let favorite = track("Favorite"), remote = track("Remote")
        context.insert(cached)
        for (playlist, tracks) in [(local, [saved, saved]), (favorites, [favorite, saved]),
                                    (recent, [historyOnly, saved]), (account, [remote])] {
            for (position, song) in tracks.enumerated() {
                context.insert(PlaylistEntry(position: position, playlist: playlist, track: song))
            }
        }
        try context.save()
        let snapshot = CarPlayLibrarySnapshot(entries: try context.fetch(FetchDescriptor<PlaylistEntry>()), playlists: playlists)
        precondition(Set(snapshot.tracks.map(\.name)) == ["Saved", "Favorite", "Remote"],
                     "Only saved membership belongs in CarPlay, never search cache or history-only tracks")
        precondition(snapshot.tracks.count == 3, "Duplicate playlist membership must not duplicate songs")
        precondition(Set(snapshot.favorites.map(\.name)) == ["Favorite", "Saved"])
        precondition(snapshot.recent.map(\.name) == ["History", "Saved"], "Preserve recent ordering")
        precondition(Set(snapshot.playlists.map(\.localID)) == [local.localID, account.localID],
                     "Show local and account playlists, without duplicating system collections")
        let empty = CarPlayLibrarySnapshot(entries: [], playlists: [])
        precondition(empty.tracks.isEmpty && empty.favorites.isEmpty && empty.recent.isEmpty && empty.playlists.isEmpty)
        for index in 0..<150 {
            context.insert(PlaylistEntry(position: index + 2, playlist: local, track: track("Long-\(index)")))
        }
        try context.save()
        let large = CarPlayLibrarySnapshot(entries: try context.fetch(FetchDescriptor<PlaylistEntry>()), playlists: playlists)
        precondition(large.tracks.count == 153, "UI limits must not truncate the source playback collection")
        print("PASS: CarPlay saved membership, deduplication, favorites, recent order, account playlists, empty state and full queues")
    }
}
