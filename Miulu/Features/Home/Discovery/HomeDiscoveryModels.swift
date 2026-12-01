import Foundation

struct HomeDiscoveryItem: Identifiable {
    enum Content {
        case playlist(LibraryPlaylistValue)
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

    init(playlist: LibraryPlaylistValue) {
        id = "playlist:\(playlist.localID.uuidString)"
        title = playlist.name
        subtitle = playlist.descriptionText.isEmpty
            ? playlist.kind.homeDisplayName
            : playlist.descriptionText
        source = playlist.source
        artworkSeed = playlist.coverSeed
        artworkURL = firstHomeArtworkURL([playlist.pictureID])
            ?? playlist.resolvedArtworkURL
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
            "歌单"
        case .album, .track:
            "\(subtitle)"
        }
    }

    var accessibilityLabel: String {
        "\(title)，\(subtitle)"
    }
}

struct HomeTrackQueueRoute: Hashable {
    let title: String
    let subtitle: String
    let source: CatalogSource
    let artworkSeed: String
    let artworkURL: String?
    let tracks: [MusicTrackSnapshot]

    init(
        title: String,
        subtitle: String,
        source: CatalogSource,
        artworkSeed: String,
        artworkURL: String?,
        tracks: [Track]
    ) {
        self.title = title
        self.subtitle = subtitle
        self.source = source
        self.artworkSeed = artworkSeed
        self.artworkURL = artworkURL

        var seenTrackIDs = Set<String>()
        self.tracks = tracks.compactMap { track in
            let snapshot = MusicTrackSnapshot(
                source: track.source,
                catalogID: track.providerID,
                playbackID: track.playbackID,
                providerType: track.providerType,
                title: track.name,
                artists: track.artistNames.isEmpty ? [track.artistName] : track.artistNames,
                album: track.albumName,
                pictureID: track.coverURL,
                lyricID: track.lyricID,
                duration: track.duration
            )
            return seenTrackIDs.insert(snapshot.id).inserted ? snapshot : nil
        }
    }
}

struct HomeFeaturedRecommendation: Identifiable {
    enum Content {
        case playlist(LibraryPlaylistValue)
        case album(Album)
        case track(Track)
        case remotePlaylist(MusicPlaylistSnapshot)
        case trackQueue(source: CatalogSource, tracks: [Track])
    }

    let id: String
    let title: String
    let subtitle: String
    let source: CatalogSource
    let artworkSeed: String
    let artworkURL: String?
    let content: Content
    let trackQueueRoute: HomeTrackQueueRoute?

    init(item: HomeDiscoveryItem) {
        title = item.title
        subtitle = item.subtitle
        source = item.source
        artworkSeed = item.artworkSeed
        artworkURL = item.artworkURL
        trackQueueRoute = nil

        switch item.content {
        case .playlist(let playlist):
            id = Self.businessID(
                kind: "playlist",
                source: playlist.source,
                providerID: playlist.providerID,
                fallback: playlist.localID.uuidString
            )
            content = .playlist(playlist)
        case .album(let album):
            id = Self.businessID(
                kind: "album",
                source: album.source,
                providerID: album.providerID,
                fallback: album.localID.uuidString
            )
            content = .album(album)
        case .track(let track):
            id = Self.businessID(
                kind: "track",
                source: track.source,
                providerID: track.providerID,
                fallback: Self.normalizedProviderID(track.playbackID)
                    ?? track.localID.uuidString
            )
            content = .track(track)
        }
    }

    init(remotePlaylist: MusicPlaylistSnapshot) {
        id = "featured:\(remotePlaylist.id)"
        title = remotePlaylist.title
        subtitle = remotePlaylist.subtitle.isEmpty
            ? "\(remotePlaylist.trackCount) 首"
            : remotePlaylist.subtitle
        source = remotePlaylist.source
        artworkSeed = remotePlaylist.id
        artworkURL = remotePlaylist.artworkURL
        content = .remotePlaylist(remotePlaylist)
        trackQueueRoute = nil
    }

    init(trackQueue tracks: [Track], source: CatalogSource) {
        id = "featured:track-queue:\(source.rawValue)"
        title = Self.queueTitle(for: source)
        subtitle = Self.queueSubtitle(trackCount: tracks.count, source: source)
        self.source = source
        artworkSeed = "\(source.rawValue):home-recommendations"
        artworkURL = tracks.lazy.compactMap(\.coverURL).first
        content = .trackQueue(source: source, tracks: tracks)
        trackQueueRoute = HomeTrackQueueRoute(
            title: title,
            subtitle: subtitle,
            source: source,
            artworkSeed: artworkSeed,
            artworkURL: artworkURL,
            tracks: tracks
        )
    }

    var accessibilityLabel: String {
        "\(title)，\(subtitle)"
    }

    var catalogDeduplicationKey: String? {
        switch content {
        case .playlist(let playlist):
            Self.catalogKey(
                kind: "playlist",
                source: playlist.source,
                providerID: playlist.providerID
            )
        case .album(let album):
            Self.catalogKey(
                kind: "album",
                source: album.source,
                providerID: album.providerID
            )
        case .track(let track):
            Self.trackDeduplicationKey(track)
        case .remotePlaylist(let playlist):
            Self.catalogKey(
                kind: "playlist",
                source: playlist.source,
                providerID: playlist.externalID
            )
        case .trackQueue:
            nil
        }
    }

    var queueOriginTitle: String? {
        guard case .trackQueue(let source, _) = content else { return nil }
        return Self.queueTitle(for: source)
    }

    static func trackDeduplicationKey(_ track: Track) -> String? {
        let providerID = normalizedProviderID(track.providerID)
            ?? normalizedProviderID(track.playbackID)
        guard let providerID else { return nil }
        return "track:\(track.source.rawValue):\(providerID)"
    }

    static func playlistDeduplicationKey(_ playlist: LibraryPlaylistValue) -> String? {
        catalogKey(kind: "playlist", source: playlist.source, providerID: playlist.providerID)
    }

    private static func businessID(
        kind: String,
        source: CatalogSource,
        providerID: String,
        fallback: String
    ) -> String {
        let identifier = normalizedProviderID(providerID) ?? fallback
        return "featured:\(kind):\(source.rawValue):\(identifier)"
    }

    private static func catalogKey(
        kind: String,
        source: CatalogSource,
        providerID: String
    ) -> String? {
        guard let providerID = normalizedProviderID(providerID) else { return nil }
        return "\(kind):\(source.rawValue):\(providerID)"
    }

    private static func normalizedProviderID(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func queueTitle(for source: CatalogSource) -> String {
        switch source {
        case .netease: "网易云每日推荐"
        case .qq: "QQ 音乐新歌"
        default: "\(source.displayName)个性推荐"
        }
    }

    private static func queueSubtitle(
        trackCount: Int,
        source: CatalogSource
    ) -> String {
        switch source {
        case .netease: "\(trackCount) 首 · 每日推荐"
        case .qq: "\(trackCount) 首 · 新歌推荐"
        default: "\(trackCount) 首 · 为你推荐"
        }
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
