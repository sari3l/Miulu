import SwiftUI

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

struct HomeSourceRecommendationsSection: View {
    let source: CatalogSource
    let isLoggedIn: Bool
    let state: HomeSourceRecommendationState
    let retry: () -> Void
    let playPlaylist: (MusicPlaylistSnapshot) async throws -> Void
    let playTrack: (Track) -> Void

    var body: some View {
        if isLoggedIn {
            LazyVStack(alignment: .leading, spacing: 24) {
                status

                if !state.playlists.isEmpty {
                    Shelf(title: playlistTitle, items: state.playlists) { item in
                        HomeRemotePlaylistCard(
                            playlist: item.snapshot,
                            playPlaylist: playPlaylist
                        )
                    }
                }

                if !state.tracks.isEmpty {
                    Shelf(title: trackTitle, items: state.tracks) { track in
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
        switch state.phase {
        case .idle:
            EmptyView()
        case .loading:
            if state.playlists.isEmpty && state.tracks.isEmpty {
                HomeRecommendationLoadingSkeleton(
                    accessibilityLabel: "正在加载\(recommendationName)"
                )
            } else {
                HomeRecommendationStatusRow(
                    systemImage: nil,
                    title: "正在更新\(recommendationName)…",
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
                title: "暂无\(recommendationName)",
                message: emptyMessage,
                showsProgress: false,
                retry: retry
            )
        case .failed(let message):
            HomeRecommendationStatusRow(
                systemImage: "exclamationmark.triangle",
                title: "\(recommendationName)加载失败",
                message: message,
                showsProgress: false,
                retry: retry
            )
        }
    }

    private var playlistTitle: String {
        switch source {
        case .netease: "网易云推荐"
        case .qq: "QQ 音乐推荐"
        default: "\(source.displayName)推荐"
        }
    }

    private var trackTitle: String {
        switch source {
        case .netease: "每日推荐 · 30 首"
        case .qq: "QQ 音乐新歌"
        default: "\(source.displayName)新歌"
        }
    }

    private var recommendationName: String {
        playlistTitle
    }

    private var emptyMessage: String {
        switch source {
        case .netease: "网易云音乐暂时没有返回推荐内容。"
        default: "\(source.displayName)暂时没有返回推荐内容。"
        }
    }
}

private struct HomeRecommendationLoadingSkeleton: View {
    let accessibilityLabel: String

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
        .accessibilityLabel(accessibilityLabel)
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
