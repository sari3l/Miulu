import Foundation
import SwiftData
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}
@main struct LegacyFixture {
    @MainActor static func main() throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(url: URL(fileURLWithPath: CommandLine.arguments[1]))])
        let context = ModelContext(container)
        let local = LocalTrackRecord(matchKey: "recording:legacy")
        local.localID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
        let localArtist = LocalArtistRecord(matchKey: "周杰伦")
        localArtist.isFavorite = true
        let localAlbum = LocalAlbumRecord(matchKey: "十一月的萧邦")
        localAlbum.isFavorite = true
        let favorites = Playlist(source: .mock, providerID: "favorites", name: "我喜欢", kind: .favorites)
        let remote = Playlist(source: .netease, providerID: "remote", name: "网易歌单", ownership: .account)
        let recent = Playlist(source: .mock, providerID: "recent", name: "最近播放", kind: .recentlyPlayed)
        for (index, source) in [CatalogSource.netease, .qq].enumerated() {
            let artist = Artist(source: source, providerID: "artist-\(source.rawValue)", name: "周杰伦")
            artist.localRecord = localArtist
            let album = Album(source: source, providerID: "album-\(source.rawValue)", name: "十一月的萧邦", artist: artist)
            album.localRecord = localAlbum
            let track = Track(source: source, providerID: "song-\(source.rawValue)", playbackID: "play-\(source.rawValue)",
                              name: "夜曲", artistNames: ["周杰伦"], albumName: album.name, duration: 226,
                              album: album, artists: [artist])
            track.localRecord = local
            track.playCount = index + 2
            context.insert(PlaylistEntry(position: index, playlist: favorites, track: track))
            context.insert(PlaylistEntry(position: index, playlist: recent, track: track))
            if source == .netease { context.insert(PlaylistEntry(position: 0, playlist: remote, track: track)) }
        }
        let localTrack = Track(source: .mock, providerID: "local-file", playbackID: "local-file",
                               name: "本地录音", artistNames: ["本地艺人"], albumName: "未关联专辑", duration: 60,
                               streamURL: "file:///fixture/local.m4a", lyrics: "[00:00]本地歌词")
        let displayAlbum = LocalAlbumRecord(matchKey: "library-group:mock:album-name:未关联专辑:本地艺人")
        displayAlbum.isFavorite = true
        context.insert(displayAlbum)
        context.insert(PlaylistEntry(position: 2, playlist: favorites, track: localTrack))
        try context.save()
    }
}
