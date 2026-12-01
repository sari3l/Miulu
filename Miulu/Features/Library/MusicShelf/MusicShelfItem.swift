#if os(iOS)
import SwiftUI

enum MusicShelfKind: String, CaseIterable, Identifiable {
    case albums, playlists, songs

    var id: Self { self }
    var title: String {
        switch self {
        case .albums: "专辑"
        case .playlists: "歌单"
        case .songs: "歌曲"
        }
    }
    var symbol: String {
        switch self {
        case .albums: "square.stack"
        case .playlists: "music.note.list"
        case .songs: "music.note"
        }
    }
    var emptyDescription: String {
        switch self {
        case .albums: "收藏歌曲后，所属专辑会出现在这里。"
        case .playlists: "创建播放列表或同步音乐账号后，就可以翻看歌单。"
        case .songs: "将歌曲加入资料库或播放列表后，就可以在这里选歌。"
        }
    }
}

struct MusicShelfItem: Identifiable, Equatable {
    enum Content: Equatable {
        case album(String)
        case playlist(UUID)
        case song(String)
    }

    let id: String
    let title: String
    let subtitle: String
    let artworkURL: String?
    let content: Content

    init(album: LibraryBrowseAlbum) {
        id = "album:" + album.id
        title = MusicDisplayText.simplified(album.value.title)
        subtitle = "\(MusicDisplayText.simplified(album.value.artist)) · \(album.rows.count) 首歌曲"
        artworkURL = album.value.artwork
        content = .album(album.id)
    }

    init(playlist: LibraryPlaylistValue) {
        id = "playlist:" + playlist.localID.uuidString
        title = MusicDisplayText.simplified(playlist.name)
        // Imported playlists do not carry a creator name. Show their actual
        // source instead of attributing them to the current user.
        let owner = playlist.ownership == .local ? "我创建" : playlist.source.displayName
        subtitle = "\(owner) · \(max(playlist.count, playlist.remoteTrackCount)) 首歌曲"
        artworkURL = playlist.resolvedArtworkURL
        content = .playlist(playlist.localID)
    }

    init(track: Track) {
        id = "song:" + track.libraryIdentity
        title = MusicDisplayText.simplified(track.name)
        let album = track.albumName.isEmpty ? "未知专辑" : track.albumName
        subtitle = MusicDisplayText.simplified("\(track.artistName) · \(album)")
        artworkURL = track.coverURL
        content = .song(track.libraryIdentity)
    }
}

enum MusicShelfStyle {
    static let background = AppTheme.Palette.charcoal
    static let foreground = AppTheme.Palette.snow
    static let secondary = AppTheme.Palette.ice.opacity(0.75)
    static let surface = Color.white.opacity(0.08)
    static let captionSpacing: CGFloat = 5
    static let reflectionOpacity = 0.16
}
#endif
