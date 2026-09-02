import SwiftUI

struct HomeFeaturedItemLink: View {
    let item: HomeDiscoveryItem
    let playPlaylist: (Playlist) -> Void
    let playTrack: (Track) -> Void
    let playAlbum: (Album) -> Void

    var body: some View {
        Group {
            switch item.content {
            case .playlist(let playlist):
                HomePlayableFeaturedCard(
                    item: item,
                    route: .playlist(playlist.localID),
                    play: { playPlaylist(playlist) }
                )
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

    @Environment(PlayerController.self) private var player
    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let route {
                    NavigationLink(value: route) {
                        HomeFeaturedCard(item: item)
                    }
                } else {
                    Button(action: playbackAction) {
                        HomeFeaturedCard(item: item)
                    }
                }
            }
            .buttonStyle(.plain)

            HomeArtworkPlayButton(
                title: item.title,
                playbackState: playbackState,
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

    private var playbackState: MediaCardPlaybackState {
        homePlaybackState(for: item, player: player)
    }

    private func playbackAction() {
        performHomePlayback(for: item, player: player, play: play)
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

struct HomePlayableMediaCard: View {
    let item: HomeDiscoveryItem
    let route: Route?
    let play: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        PlayableMediaCard(
            title: item.title,
            subtitle: item.mediaSubtitle,
            seed: item.artworkSeed,
            url: item.artworkURL,
            navigationValue: route,
            playbackState: playbackState,
            playbackAction: playbackAction,
            navigationAccessibilityLabel: item.accessibilityLabel
        )
    }

    private var playbackState: MediaCardPlaybackState {
        homePlaybackState(for: item, player: player)
    }

    private func playbackAction() {
        performHomePlayback(for: item, player: player, play: play)
    }
}

private func homePlaybackState(
    for item: HomeDiscoveryItem,
    player: PlayerController
) -> MediaCardPlaybackState {
    guard homeItemIsCurrent(item, player: player) else { return .idle }
    if player.isResolving { return .loading }
    return player.isPlaying ? .playing : .paused
}

private func homeItemIsCurrent(
    _ item: HomeDiscoveryItem,
    player: PlayerController
) -> Bool {
    guard let currentTrack = player.currentTrack else { return false }
    switch item.content {
    case .playlist(let playlist):
        return player.queueOriginPlaylistID == playlist.localID
    case .album(let album):
        return currentTrack.album?.localID == album.localID
            || (
                currentTrack.source == album.source
                    && currentTrack.albumID == album.providerID
            )
    case .track(let track):
        return currentTrack.source == track.source
            && currentTrack.playbackID == track.playbackID
    }
}

private func performHomePlayback(
    for item: HomeDiscoveryItem,
    player: PlayerController,
    play: () -> Void
) {
    guard homeItemIsCurrent(item, player: player) else {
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
        .help(accessibilityLabel)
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
