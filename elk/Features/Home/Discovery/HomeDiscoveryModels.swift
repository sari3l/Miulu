import Foundation

struct HomeDiscoveryItem: Identifiable {
    enum Content {
        case playlist(Playlist)
        case album(Album)
        case track(Track)
    }

    let id: String
    let title: String
    let subtitle: String
    let source: CatalogSource
    let artworkSeed: String
    let artworkURL: String?
    let content: Content

    init(playlist: Playlist) {
        id = "playlist:\(playlist.localID.uuidString)"
        title = playlist.name
        subtitle = playlist.descriptionText.isEmpty
            ? playlist.kind.homeDisplayName
            : playlist.descriptionText
        source = playlist.source
        artworkSeed = playlist.coverSeed
        artworkURL = firstHomeArtworkURL(
            [playlist.pictureID] + playlist.orderedTracks.map(\.coverURL)
        )
        content = .playlist(playlist)
    }

    init(album: Album) {
        id = "album:\(album.localID.uuidString)"
        title = album.name
        subtitle = album.artistName
        source = album.source
        artworkSeed = albumArtworkSeed(album)
        artworkURL = firstHomeArtworkURL(
            [album.pictureID] + album.orderedTracks.map(\.coverURL)
        )
        content = .album(album)
    }

    init(track: Track) {
        id = "track:\(track.localID.uuidString)"
        title = track.name
        subtitle = track.artistName
        source = track.source
        artworkSeed = track.sourceIdentity
        artworkURL = track.coverURL
        content = .track(track)
    }

    var mediaSubtitle: String {
        switch content {
        case .playlist:
            "歌单 · \(source.displayName)"
        case .album, .track:
            "\(subtitle) · \(source.displayName)"
        }
    }

    var accessibilityLabel: String {
        "\(title)，\(subtitle)，来源\(source.displayName)"
    }
}

private func firstHomeArtworkURL(_ candidates: [String?]) -> String? {
    candidates.lazy.compactMap { candidate in
        guard let candidate else { return nil }
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }.first
}

struct HomeMusicServiceCollection: Identifiable {
    let source: CatalogSource
    let items: [HomeDiscoveryItem]

    var id: CatalogSource { source }
    var title: String { "来自 \(source.displayName)" }
}

enum HomeRecommendationLoadPhase: Equatable {
    case idle
    case loading
    case loaded
    case empty
    case failed(String)
}

struct HomeSourceRecommendationState {
    var phase: HomeRecommendationLoadPhase = .idle
    var playlists: [HomeRecommendedPlaylist] = []
    var tracks: [Track] = []
    var loadedAccountID: String?
    var loadedSessionVersion: UInt64?
}

struct HomeRecommendedPlaylist: Identifiable {
    let snapshot: MusicPlaylistSnapshot

    var id: String {
        "\(snapshot.ownerAccountID):\(snapshot.id)"
    }
}

private extension PlaylistKind {
    var homeDisplayName: String {
        switch self {
        case .playlist: "播放列表"
        case .radio: "电台"
        case .mix: "混合播放"
        case .favorites: "喜爱歌曲"
        case .recentlyPlayed: "最近播放"
        }
    }
}
