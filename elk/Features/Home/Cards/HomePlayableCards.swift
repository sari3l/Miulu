import SwiftUI

struct HomeFeaturedItemLink: View {
    let item: HomeFeaturedRecommendation
    let playPlaylist: (LibraryPlaylistValue) -> Void
    let playTrack: (Track) -> Void
    let playAlbum: (Album) -> Void
    let playRemotePlaylist: (MusicPlaylistSnapshot, PlaybackIntent) async throws -> Void
    let playTrackQueue: (CatalogSource, [Track]) -> Void

    @Environment(PlayerController.self) private var player
    @State private var isHovering = false
    @State private var remotePlaybackPhase = HomeRemotePlaylistPlaybackPhase.idle

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            primaryAction

            HomeFeaturedPlaybackOverlay(
                title: item.title,
                playbackIdentity: playbackIdentity,
                remotePlaybackPhase: remotePlaybackPhase,
                isVisible: showsPlayButton,
                action: playbackAction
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

    private var primaryAction: some View {
        HomeFeaturedPrimaryControl(
            card: featuredCard,
            route: primaryRoute,
            playbackIdentity: playbackIdentity,
            remotePlaybackPhase: remotePlaybackPhase,
            accessibilityLabel: item.accessibilityLabel,
            action: playbackAction
        )
    }

    private var featuredCard: HomeFeaturedCard {
        HomeFeaturedCard(
            title: item.title,
            subtitle: cardSubtitle,
            artworkSeed: item.artworkSeed,
            artworkURL: item.artworkURL
        )
    }

    private var cardSubtitle: String {
        switch remotePlaybackPhase {
        case .idle:
            item.subtitle
        case .loading:
            "正在加载歌曲…"
        case .failed:
            "播放失败，点击重试"
        }
    }

    private var primaryRoute: Route? {
        switch item.content {
        case .playlist(let playlist): .playlist(playlist.localID)
        case .album(let album): .album(album.localID)
        case .track: nil
        case .remotePlaylist(let playlist): .homeRecommendedPlaylist(playlist)
        case .trackQueue:
            item.trackQueueRoute.map(Route.homeRecommendedTracks)
        }
    }

    private var playbackIdentity: HomePlaybackIdentity {
        HomePlaybackIdentity(featuredItem: item)
    }

    private func playbackAction() {
        switch item.content {
        case .playlist(let playlist):
            performHomePlayback(
                for: playbackIdentity,
                player: player,
                play: { playPlaylist(playlist) }
            )
        case .album(let album):
            performHomePlayback(
                for: playbackIdentity,
                player: player,
                play: { playAlbum(album) }
            )
        case .track(let track):
            performHomePlayback(
                for: playbackIdentity,
                player: player,
                play: { playTrack(track) }
            )
        case .remotePlaylist(let playlist):
            playRemote(playlist)
        case .trackQueue(let source, let tracks):
            playQueue(source: source, tracks: tracks)
        }
    }

    private func playRemote(_ playlist: MusicPlaylistSnapshot) {
        guard remotePlaybackPhase != .loading else { return }
        if homeFeaturedItemIsCurrent(playbackIdentity, player: player) {
            toggleCurrentPlayback()
            return
        }

        remotePlaybackPhase = .loading
        let intent = player.beginPlaybackIntent()
        Task {
            do {
                try await playRemotePlaylist(playlist, intent)
                remotePlaybackPhase = .idle
            } catch is CancellationError {
                remotePlaybackPhase = .idle
            } catch {
                guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else {
                    remotePlaybackPhase = .idle
                    return
                }
                remotePlaybackPhase = .failed(error.localizedDescription)
            }
        }
    }

    private func playQueue(source: CatalogSource, tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if homeFeaturedItemIsCurrent(playbackIdentity, player: player) {
            if !player.isPlaying, player.progress >= 0.999 {
                playTrackQueue(source, tracks)
            } else {
                player.toggle()
            }
            return
        }
        playTrackQueue(source, tracks)
    }

    private func toggleCurrentPlayback() {
        if !player.isPlaying, player.progress >= 0.999 {
            player.restartCurrentTrack()
        } else {
            player.toggle()
        }
    }
}

private enum HomeRemotePlaylistPlaybackPhase: Equatable {
    case idle
    case loading
    case failed(String)
}

private struct HomeFeaturedPrimaryControl: View {
    let card: HomeFeaturedCard
    let route: Route?
    let playbackIdentity: HomePlaybackIdentity
    let remotePlaybackPhase: HomeRemotePlaylistPlaybackPhase
    let accessibilityLabel: String
    let action: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        Group {
            if let route {
                MusicArtworkNavigationLink(value: route, matchesArtworkOnly: true) {
                    card.equatable()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityHint("查看详情")
            } else {
#if os(iOS)
                IOSNowPlayingArtworkButton(
                    title: card.title,
                    isCurrent: homeFeaturedItemIsCurrent(playbackIdentity, player: player),
                    play: action,
                    matchesArtworkOnly: true
                ) { card.equatable() }
#else
                Button(action: action) { card.equatable() }
                .buttonStyle(.plain)
                .disabled(playbackState.isLoading)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityHint(primaryAccessibilityHint)
#endif
            }
        }
        .help(helpText)
    }

    private var playbackState: MediaCardPlaybackState {
        homeFeaturedPlaybackState(
            for: playbackIdentity,
            remotePlaybackPhase: remotePlaybackPhase,
            player: player
        )
    }

    private var primaryAccessibilityHint: String {
        switch remotePlaybackPhase {
        case .failed:
            return "重新加载并播放这个歌单"
        case .idle, .loading:
            return playbackState.isPlaying ? "暂停播放" : "开始播放"
        }
    }

    private var helpText: String {
        if route != nil { return "查看\(card.title)" }
        if case .failed(let message) = remotePlaybackPhase { return message }
        return playbackState.isPlaying ? "暂停\(card.title)" : "播放\(card.title)"
    }
}

private struct HomeFeaturedPlaybackOverlay: View {
    let title: String
    let playbackIdentity: HomePlaybackIdentity
    let remotePlaybackPhase: HomeRemotePlaylistPlaybackPhase
    let isVisible: Bool
    let action: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        HomeArtworkPlayButton(
            title: title,
            playbackState: playbackState,
            isVisible: isVisible,
            helpText: helpText,
            action: action
        )
    }

    private var playbackState: MediaCardPlaybackState {
        homeFeaturedPlaybackState(
            for: playbackIdentity,
            remotePlaybackPhase: remotePlaybackPhase,
            player: player
        )
    }

    private var helpText: String {
        if case .failed(let message) = remotePlaybackPhase { return message }
        return playbackState.isPlaying ? "暂停\(title)" : "播放\(title)"
    }
}

private struct HomeFeaturedCard: View, Equatable {
    let title: String
    let subtitle: String
    let artworkSeed: String
    let artworkURL: String?

    var body: some View {
        ArtworkView(
            seed: artworkSeed,
            url: artworkURL,
            cornerRadius: 14,
            targetSize: 900
        )
        .aspectRatio(0.78, contentMode: .fit)
        .musicArtworkSource()
        .overlay {
            LinearGradient(
                colors: [.clear, .black.opacity(0.08), .black.opacity(0.78)],
                startPoint: .top,
                endPoint: .bottom
            )
            .clipShape(.rect(cornerRadius: 14))
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 4) {
                Text(MusicDisplayText.simplified(title))
                    .font(.title3.weight(.bold))
                    .lineLimit(2)
                Text(MusicDisplayText.simplified(subtitle))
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

struct HomePlayableMediaCard: View {
    let item: HomeDiscoveryItem
    let route: Route?
    let play: () -> Void

    var body: some View {
        HomePlayableMediaCardPlaybackAdapter(
            title: item.title,
            subtitle: item.mediaSubtitle,
            seed: item.artworkSeed,
            url: item.artworkURL,
            route: route,
            playbackIdentity: HomePlaybackIdentity(discoveryItem: item),
            accessibilityLabel: item.accessibilityLabel,
            play: play
        )
    }
}

private struct HomePlayableMediaCardPlaybackAdapter: View {
    let title: String
    let subtitle: String
    let seed: String
    let url: String?
    let route: Route?
    let playbackIdentity: HomePlaybackIdentity
    let accessibilityLabel: String
    let play: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        PlayableMediaCard(
            title: title,
            subtitle: subtitle,
            seed: seed,
            url: url,
            navigationValue: route,
            playbackState: playbackState,
            playbackAction: playbackAction,
            navigationAccessibilityLabel: accessibilityLabel,
            opensPlayerOnArtworkTap: route == nil
        )
    }

    private var playbackState: MediaCardPlaybackState {
        homePlaybackState(for: playbackIdentity, player: player)
    }

    private func playbackAction() {
        performHomePlayback(for: playbackIdentity, player: player, play: play)
    }
}

private enum HomePlaybackIdentity: Equatable {
    case playlist(UUID)
    case album(UUID)
    case track(source: CatalogSource, playbackID: String)
    case remotePlaylist(String)
    case trackQueue(source: CatalogSource, originTitle: String)

    init(discoveryItem item: HomeDiscoveryItem) {
        switch item.content {
        case .playlist(let playlist):
            self = .playlist(playlist.localID)
        case .album(let album):
            self = .album(album.localID)
        case .track(let track):
            self = .track(source: track.source, playbackID: track.playbackID)
        }
    }

    init(featuredItem item: HomeFeaturedRecommendation) {
        switch item.content {
        case .playlist(let playlist):
            self = .playlist(playlist.localID)
        case .album(let album):
            self = .album(album.localID)
        case .track(let track):
            self = .track(source: track.source, playbackID: track.playbackID)
        case .remotePlaylist(let playlist):
            self = .remotePlaylist(playlist.id)
        case .trackQueue(let source, _):
            self = .trackQueue(
                source: source,
                originTitle: item.queueOriginTitle ?? item.title
            )
        }
    }
}

private func homeFeaturedPlaybackState(
    for playbackIdentity: HomePlaybackIdentity,
    remotePlaybackPhase: HomeRemotePlaylistPlaybackPhase,
    player: PlayerController
) -> MediaCardPlaybackState {
    if remotePlaybackPhase == .loading { return .loading }
    guard homeFeaturedItemIsCurrent(playbackIdentity, player: player) else {
        return .idle
    }
    if player.isResolving { return .loading }
    return player.isPlaying ? .playing : .paused
}

private func homeFeaturedItemIsCurrent(
    _ playbackIdentity: HomePlaybackIdentity,
    player: PlayerController
) -> Bool {
    switch playbackIdentity {
    case .playlist(let localID):
        player.queueOriginPlaylistID == localID
    case .album(let localID):
        player.queueOriginAlbumLocalID == localID
    case .track(let source, let playbackID):
        !player.hasAlbumQueueOrigin
            && player.currentTrack?.source == source
            && player.currentTrack?.playbackID == playbackID
    case .remotePlaylist(let id):
        player.queueOriginRemotePlaylistID == id
    case .trackQueue(let source, let originTitle):
        player.queueOriginTitle == originTitle
            && player.currentTrack?.source == source
    }
}

private func homePlaybackState(
    for playbackIdentity: HomePlaybackIdentity,
    player: PlayerController
) -> MediaCardPlaybackState {
    guard homeDiscoveryItemIsCurrent(playbackIdentity, player: player) else { return .idle }
    if player.isResolving { return .loading }
    return player.isPlaying ? .playing : .paused
}

private func homeDiscoveryItemIsCurrent(
    _ playbackIdentity: HomePlaybackIdentity,
    player: PlayerController
) -> Bool {
    switch playbackIdentity {
    case .playlist(let localID):
        return player.queueOriginPlaylistID == localID
    case .album(let localID):
        return player.queueOriginAlbumLocalID == localID
    case .track(let source, let playbackID):
        guard let currentTrack = player.currentTrack else { return false }
        return !player.hasAlbumQueueOrigin
            && currentTrack.source == source
            && currentTrack.playbackID == playbackID
    case .remotePlaylist, .trackQueue:
        return false
    }
}

private func performHomePlayback(
    for playbackIdentity: HomePlaybackIdentity,
    player: PlayerController,
    play: () -> Void
) {
    guard homeDiscoveryItemIsCurrent(playbackIdentity, player: player) else {
        play()
        return
    }
    if !player.isPlaying, player.progress >= 0.999 {
        player.restartCurrentTrack()
    } else {
        player.toggle()
    }
}

private struct HomeArtworkPlayButton: View {
    let title: String
    let playbackState: MediaCardPlaybackState
    let isVisible: Bool
    let helpText: String
    let action: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            Group {
                if playbackState.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(
                        systemName: playbackState.isPlaying
                            ? "pause.fill"
                            : "play.fill"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: playbackState.isPlaying ? 0 : 0.5)
                }
            }
                .frame(width: 32, height: 32)
                .background(.black.opacity(0.58), in: Circle())
                .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .opacity(showsControl ? 1 : 0)
        .scaleEffect(showsControl ? 1 : 0.86)
        .allowsHitTesting(showsControl)
        .disabled(playbackState.isLoading)
        .animation(.easeInOut(duration: 0.18), value: showsControl)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .help(helpText)
    }

    private var showsControl: Bool {
        isVisible || isFocused
    }

    private var accessibilityLabel: String {
        switch playbackState {
        case .idle, .paused: "播放\(title)"
        case .loading: "正在加载\(title)"
        case .playing: "暂停\(title)"
        }
    }

    private var accessibilityValue: String {
        switch playbackState {
        case .idle: "未播放"
        case .loading: "正在加载"
        case .playing: "正在播放"
        case .paused: "已暂停"
        }
    }
}
