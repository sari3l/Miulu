import SwiftUI
#if DEBUG
import OSLog
#endif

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

enum HomeDiscoveryComposer {
    private static let featuredLimit = 10
    private static let sourceSectionLimit = 12
    private static let visibleSources: [CatalogSource] = [.netease, .qq, .joox, .mock]

    static func featuredRecommendations(
        playlists: [Playlist],
        recentTracks: [Track],
        albums: [Album],
        tracks: [Track]
    ) -> [HomeDiscoveryItem] {
        let eligiblePlaylists = playlists.filter { playlist in
            isDiscoverable(playlist)
        }
        var result: [HomeDiscoveryItem] = []
        var seen = Set<String>()

        for source in visibleSources {
            let sourcePlaylists = eligiblePlaylists
                .filter { $0.source == source }
                .sorted { lhs, rhs in playlistRecency(lhs, rhs) }
            let preferredPlaylist = sourcePlaylists.first(where: {
                $0.ownership == .account
            }) ?? sourcePlaylists.first(where: { $0.isFeatured })

            if let preferredPlaylist {
                append(HomeDiscoveryItem(playlist: preferredPlaylist), to: &result, seen: &seen)
            } else if let recentTrack = recentTracks.first(where: { $0.source == source }) {
                append(HomeDiscoveryItem(track: recentTrack), to: &result, seen: &seen)
            } else if let album = albums.first(where: { $0.source == source }) {
                append(HomeDiscoveryItem(album: album), to: &result, seen: &seen)
            } else if let track = tracks.first(where: { $0.source == source }) {
                append(HomeDiscoveryItem(track: track), to: &result, seen: &seen)
            }
        }

        let accountPlaylists = eligiblePlaylists
            .filter { $0.ownership == .account }
            .sorted { lhs, rhs in playlistRecency(lhs, rhs) }
        let featuredPlaylists = eligiblePlaylists
            .filter { $0.isFeatured }
            .sorted { lhs, rhs in playlistRecency(lhs, rhs) }
        let localAlbums = albums.filter { $0.source == .mock }
        let localTracks = tracks.filter { $0.source == .mock }

        let fillItems = accountPlaylists.map { HomeDiscoveryItem(playlist: $0) }
            + featuredPlaylists.map { HomeDiscoveryItem(playlist: $0) }
            + recentTracks.map { HomeDiscoveryItem(track: $0) }
            + localAlbums.map { HomeDiscoveryItem(album: $0) }
            + localTracks.map { HomeDiscoveryItem(track: $0) }

        for item in fillItems where result.count < featuredLimit {
            append(item, to: &result, seen: &seen)
        }
        return result
    }

    static func musicServiceCollections(
        playlists: [Playlist],
        recentTracks: [Track],
        albums: [Album],
        tracks: [Track]
    ) -> [HomeMusicServiceCollection] {
        CatalogSource.remoteSources.compactMap { source in
            let sourcePlaylists = playlists
                .filter {
                    $0.source == source
                        && $0.ownership == .account
                        && isDiscoverable($0)
                }
                .sorted { lhs, rhs in playlistRecency(lhs, rhs) }
                .map { HomeDiscoveryItem(playlist: $0) }
            let sourceAlbums = albums
                .filter { $0.source == source }
                .map { HomeDiscoveryItem(album: $0) }
            let recentSourceTracks = recentTracks
                .filter { $0.source == source }
                .map { HomeDiscoveryItem(track: $0) }
            let importedSourceTracks = tracks
                .filter { $0.source == source }
                .map { HomeDiscoveryItem(track: $0) }

            var items: [HomeDiscoveryItem] = []
            var seen = Set<String>()
            let candidates = sourcePlaylists
                + recentSourceTracks
                + sourceAlbums
                + importedSourceTracks
            for item in candidates where items.count < sourceSectionLimit {
                append(item, to: &items, seen: &seen)
            }
            guard !items.isEmpty else { return nil }
            return HomeMusicServiceCollection(source: source, items: items)
        }
    }

    private static func isDiscoverable(_ playlist: Playlist) -> Bool {
        !playlist.isSystemCollection && playlist.kind != .radio
    }

    private static func playlistRecency(_ lhs: Playlist, _ rhs: Playlist) -> Bool {
        let lhsDate = lhs.lastSyncedAt ?? lhs.createdAt
        let rhsDate = rhs.lastSyncedAt ?? rhs.createdAt
        if lhsDate != rhsDate { return lhsDate > rhsDate }
        return lhs.localID.uuidString < rhs.localID.uuidString
    }

    private static func append(
        _ item: HomeDiscoveryItem,
        to items: inout [HomeDiscoveryItem],
        seen: inout Set<String>
    ) {
        guard seen.insert(item.id).inserted else { return }
        items.append(item)
    }
}

struct HomeHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("主页")
                .font(.system(size: 34, weight: .bold))
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)
        }
        .padding(.horizontal, 28)
        .padding(.top, 6)
    }
}

struct HomeFeaturedSection: View {
    let items: [HomeDiscoveryItem]
    let playTrack: (Track) -> Void
    let playAlbum: (Album) -> Void

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("专属精选推荐")
                        .font(.title2.weight(.bold))
                    Text("基于你的资料库、账号歌单与最近播放")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(items) { item in
                            HomeFeaturedItemLink(
                                item: item,
                                playTrack: playTrack,
                                playAlbum: playAlbum
                            )
                                .containerRelativeFrame(
                                    .horizontal,
                                    count: visibleCardCount,
                                    span: 1,
                                    spacing: 18
                                )
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                }
            }
        }
    }

    private var visibleCardCount: Int {
#if os(macOS)
        4
#else
        2
#endif
    }
}

private struct HomeFeaturedItemLink: View {
    let item: HomeDiscoveryItem
    let playTrack: (Track) -> Void
    let playAlbum: (Album) -> Void

    var body: some View {
        Group {
            switch item.content {
            case .playlist(let playlist):
                NavigationLink(value: Route.playlist(playlist.localID)) {
                    HomeFeaturedCard(item: item)
                }
            case .album(let album):
                HomePlayableFeaturedCard(
                    item: item,
                    route: .album(album.localID),
                    play: { playAlbum(album) }
                )
            case .track(let track):
                HomePlayableFeaturedCard(
                    item: item,
                    route: nil,
                    play: { playTrack(track) }
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityLabel)
    }
}

private struct HomePlayableFeaturedCard: View {
    let item: HomeDiscoveryItem
    let route: Route?
    let play: () -> Void
    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let route {
                    NavigationLink(value: route) {
                        HomeFeaturedCard(item: item)
                    }
                } else {
                    Button(action: play) {
                        HomeFeaturedCard(item: item)
                    }
                }
            }
            .buttonStyle(.plain)

            HomeArtworkPlayButton(
                title: item.title,
                isVisible: showsPlayButton,
                action: play
            )
            .padding(16)
        }
        .onHover { isHovering = $0 }
    }

    private var showsPlayButton: Bool {
#if os(macOS)
        isHovering
#else
        true
#endif
    }
}

private struct HomeFeaturedCard: View {
    let item: HomeDiscoveryItem

    var body: some View {
        ArtworkView(
            seed: item.artworkSeed,
            url: item.artworkURL,
            cornerRadius: 14,
            targetSize: 900
        )
        .aspectRatio(0.78, contentMode: .fit)
        .overlay {
            LinearGradient(
                colors: [.clear, .black.opacity(0.08), .black.opacity(0.78)],
                startPoint: .top,
                endPoint: .bottom
            )
            .clipShape(.rect(cornerRadius: 14))
        }
        .overlay(alignment: .topTrailing) {
            SourceBadge(source: item.source, isEmphasized: true)
                .padding(14)
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.title3.weight(.bold))
                    .lineLimit(2)
                Text(item.subtitle)
                    .font(.subheadline)
                    .lineLimit(2)
                    .foregroundStyle(.white.opacity(0.82))
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.32), radius: 4, y: 1)
            .padding(16)
        }
        .shadow(color: .black.opacity(0.16), radius: 12, y: 6)
    }
}

struct HomeRecentlyPlayedSection: View {
    let tracks: [Track]
    let playlistID: UUID?
    let playTrack: (Track) -> Void

    var body: some View {
        Shelf(
            title: "最近播放",
            items: Array(tracks.prefix(12)),
            showsTitleChevron: playlistID != nil,
            titleRoute: playlistID.map(Route.playlist)
        ) { track in
            HomePlayableMediaCard(
                item: HomeDiscoveryItem(track: track),
                route: nil,
                play: { playTrack(track) }
            )
        }
    }
}

struct HomeMusicServiceSection: View {
    let section: HomeMusicServiceCollection
    let playTrack: (Track) -> Void
    let playAlbum: (Album) -> Void

    var body: some View {
        Shelf(title: section.title, items: section.items) { item in
            HomeDiscoveryMediaLink(
                item: item,
                playTrack: playTrack,
                playAlbum: playAlbum
            )
        }
    }
}

private struct HomeDiscoveryMediaLink: View {
    let item: HomeDiscoveryItem
    let playTrack: (Track) -> Void
    let playAlbum: (Album) -> Void

    var body: some View {
        Group {
            switch item.content {
            case .playlist(let playlist):
                NavigationLink(value: Route.playlist(playlist.localID)) {
                    card
                }
            case .album(let album):
                HomePlayableMediaCard(
                    item: item,
                    route: .album(album.localID),
                    play: { playAlbum(album) }
                )
            case .track(let track):
                HomePlayableMediaCard(
                    item: item,
                    route: nil,
                    play: { playTrack(track) }
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityLabel)
    }

    private var card: some View {
        MediaCard(
            title: item.title,
            subtitle: item.mediaSubtitle,
            seed: item.artworkSeed,
            url: item.artworkURL
        )
    }
}

struct HomeAlbumsSection: View {
    let albums: [Album]
    let playAlbum: (Album) -> Void

    var body: some View {
        if !albums.isEmpty {
            Shelf(
                title: "新专速递",
                items: albums,
                showsTitleChevron: true,
                titleRoute: .libraryAlbums
            ) { album in
                HomePlayableMediaCard(
                    item: HomeDiscoveryItem(album: album),
                    route: .album(album.localID),
                    play: { playAlbum(album) }
                )
            }
        }
    }
}

enum HomeRecommendationLoadPhase: Equatable {
    case idle
    case loading
    case loaded
    case empty
    case failed(String)
}

struct HomeRecommendedPlaylist: Identifiable {
    let snapshot: MusicPlaylistSnapshot

    var id: String {
        "\(snapshot.ownerAccountID):\(snapshot.id)"
    }
}

struct HomeNeteaseRecommendationsSection: View {
    let isLoggedIn: Bool
    let phase: HomeRecommendationLoadPhase
    let playlists: [HomeRecommendedPlaylist]
    let dailyTracks: [Track]
    let retry: () -> Void
    let playPlaylist: (MusicPlaylistSnapshot) async throws -> Void
    let playTrack: (Track) -> Void

    var body: some View {
        if isLoggedIn {
            LazyVStack(alignment: .leading, spacing: 24) {
                status

                if !playlists.isEmpty {
                    Shelf(title: "网易云推荐", items: playlists) { item in
                        HomeRemotePlaylistCard(
                            playlist: item.snapshot,
                            playPlaylist: playPlaylist
                        )
                    }
                }

                if !dailyTracks.isEmpty {
                    Shelf(title: "每日推荐 · 30 首", items: dailyTracks) { track in
                        HomePlayableMediaCard(
                            item: HomeDiscoveryItem(track: track),
                            route: nil,
                            play: { playTrack(track) }
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch phase {
        case .idle:
            EmptyView()
        case .loading:
            if playlists.isEmpty && dailyTracks.isEmpty {
                HomeRecommendationLoadingSkeleton()
            } else {
                HomeRecommendationStatusRow(
                    systemImage: nil,
                    title: "正在更新网易云推荐…",
                    message: nil,
                    showsProgress: true,
                    retry: nil
                )
            }
        case .loaded:
            EmptyView()
        case .empty:
            HomeRecommendationStatusRow(
                systemImage: "music.note.list",
                title: "暂无网易云推荐",
                message: "网易云音乐暂时没有返回推荐内容。",
                showsProgress: false,
                retry: retry
            )
        case .failed(let message):
            HomeRecommendationStatusRow(
                systemImage: "exclamationmark.triangle",
                title: "网易云推荐加载失败",
                message: message,
                showsProgress: false,
                retry: retry
            )
        }
    }
}

private struct HomeRecommendationLoadingSkeleton: View {
    var body: some View {
        SkeletonLoadingGroup {
            VStack(alignment: .leading, spacing: 12) {
                SkeletonBlock(cornerRadius: 5, isAnimated: false)
                    .frame(width: 150, height: 24)
                    .padding(.horizontal, 20)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(0..<5, id: \.self) { _ in
                            MediaCardSkeleton()
                                .frame(width: 160, alignment: .topLeading)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载网易云推荐")
    }
}

private struct HomeRecommendationStatusRow: View {
    let systemImage: String?
    let title: String
    let message: String?
    let showsProgress: Bool
    let retry: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            if showsProgress {
                ProgressView()
                    .controlSize(.small)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if let message, !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 12)

            if let retry {
                Button("重试", action: retry)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private enum HomeRemotePlaylistPlaybackPhase: Equatable {
    case idle
    case loading
    case failed(String)
}

private struct HomeRemotePlaylistCard: View {
    let playlist: MusicPlaylistSnapshot
    let playPlaylist: (MusicPlaylistSnapshot) async throws -> Void
    @State private var phase: HomeRemotePlaylistPlaybackPhase = .idle
    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Button(action: startPlayback) {
                MediaCard(
                    title: playlist.title,
                    subtitle: subtitle,
                    seed: playlist.id,
                    url: playlist.artworkURL
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放歌单\(playlist.title)")

            HomeArtworkPlayButton(
                title: playlist.title,
                isVisible: showsPlayButton,
                action: startPlayback
            )
            .padding(.trailing, 10)
            .padding(.bottom, 60)
        }
        .onHover { isHovering = $0 }
        .help(helpText)
    }

    private var subtitle: String {
        switch phase {
        case .loading:
            "正在加载歌曲…"
        case .failed:
            "播放失败，点击重试"
        case .idle:
            playlist.subtitle.isEmpty
                ? "\(playlist.trackCount) 首 · 网易云音乐"
                : playlist.subtitle
        }
    }

    private var helpText: String {
        if case .failed(let message) = phase { return message }
        return "从头播放\(playlist.title)"
    }

    private var showsPlayButton: Bool {
#if os(macOS)
        isHovering
#else
        true
#endif
    }

    private func startPlayback() {
        guard phase != .loading else { return }
        phase = .loading
        Task {
            do {
                try await playPlaylist(playlist)
                phase = .idle
            } catch is CancellationError {
                phase = .idle
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}

private struct HomePlayableMediaCard: View {
    let item: HomeDiscoveryItem
    let route: Route?
    let play: () -> Void
    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let route {
                    NavigationLink(value: route) {
                        card
                    }
                } else {
                    Button(action: play) {
                        card
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.accessibilityLabel)

            HomeArtworkPlayButton(
                title: item.title,
                isVisible: showsPlayButton,
                action: play
            )
            .padding(.trailing, 10)
            .padding(.bottom, 60)
        }
        .onHover { isHovering = $0 }
    }

    private var card: some View {
        MediaCard(
            title: item.title,
            subtitle: item.mediaSubtitle,
            seed: item.artworkSeed,
            url: item.artworkURL
        )
    }

    private var showsPlayButton: Bool {
#if os(macOS)
        isHovering
#else
        true
#endif
    }
}

private struct HomeArtworkPlayButton: View {
    let title: String
    let isVisible: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .offset(x: 0.5)
                .frame(width: 32, height: 32)
                .background(.black.opacity(0.58), in: Circle())
                .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .opacity(isVisible ? 1 : 0)
        .scaleEffect(isVisible ? 1 : 0.86)
        .allowsHitTesting(isVisible)
        .animation(.easeInOut(duration: 0.18), value: isVisible)
        .accessibilityLabel("从头播放\(title)")
    }
}

nonisolated struct HomeSourceDiagnostic: Hashable, Sendable {
    let source: CatalogSource
    let playlistCount: Int
    let trackCount: Int
    let albumCount: Int
    let playlistArtworkPercent: Int
    let trackArtworkPercent: Int
    let albumArtworkPercent: Int
    let titleSamples: [String]

    var fingerprint: String {
        [
            source.rawValue,
            String(playlistCount),
            String(trackCount),
            String(albumCount),
            String(playlistArtworkPercent),
            String(trackArtworkPercent),
            String(albumArtworkPercent),
            titleSamples.joined(separator: ","),
        ].joined(separator: ":")
    }

    @MainActor
    static func make(
        playlists: [Playlist],
        tracks: [Track],
        albums: [Album]
    ) -> [HomeSourceDiagnostic] {
        [CatalogSource.mock, .netease, .qq, .joox].map { source in
            let sourcePlaylists = playlists.filter { $0.source == source }
            let sourceTracks = tracks.filter { $0.source == source }
            let sourceAlbums = albums.filter { $0.source == source }
            let samples = (
                sourcePlaylists.prefix(1).map(\.name)
                    + sourceAlbums.prefix(1).map(\.name)
                    + sourceTracks.prefix(1).map(\.name)
            ).map(safeTitleSample)
            return HomeSourceDiagnostic(
                source: source,
                playlistCount: sourcePlaylists.count,
                trackCount: sourceTracks.count,
                albumCount: sourceAlbums.count,
                playlistArtworkPercent: percentage(
                    populated: sourcePlaylists.lazy.filter { $0.pictureID?.isEmpty == false }.count,
                    total: sourcePlaylists.count
                ),
                trackArtworkPercent: percentage(
                    populated: sourceTracks.lazy.filter { $0.coverURL?.isEmpty == false }.count,
                    total: sourceTracks.count
                ),
                albumArtworkPercent: percentage(
                    populated: sourceAlbums.lazy.filter { $0.pictureID?.isEmpty == false }.count,
                    total: sourceAlbums.count
                ),
                titleSamples: samples
            )
        }
    }

    private static func percentage(populated: Int, total: Int) -> Int {
        guard total > 0 else { return 0 }
        return populated * 100 / total
    }

    private static func safeTitleSample(_ value: String) -> String {
        let singleLine = value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return String(singleLine.prefix(24))
    }
}

extension CatalogResponseDiagnostics {
    static func homeLibrarySnapshot(_ summaries: [HomeSourceDiagnostic]) {
#if DEBUG
        let logger = Logger(
            subsystem: Bundle.main.bundleIdentifier ?? "elk",
            category: "CatalogResponse"
        )
        for summary in summaries {
            let samples = summary.titleSamples.joined(separator: " / ")
            logger.debug(
                "home source=\(summary.source.rawValue, privacy: .public) playlists=\(summary.playlistCount, privacy: .public) tracks=\(summary.trackCount, privacy: .public) albums=\(summary.albumCount, privacy: .public) playlist_artwork_pct=\(summary.playlistArtworkPercent, privacy: .public) track_artwork_pct=\(summary.trackArtworkPercent, privacy: .public) album_artwork_pct=\(summary.albumArtworkPercent, privacy: .public) title_samples=\(samples, privacy: .public)"
            )
        }
#endif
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
