import SwiftUI

struct HomeFeaturedItemLink: View {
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

private enum HomeRemotePlaylistPlaybackPhase: Equatable {
    case idle
    case loading
    case failed(String)
}

struct HomeRemotePlaylistCard: View {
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
        guard isCurrent else { return .idle }
        if player.isResolving { return .loading }
        return player.isPlaying ? .playing : .paused
    }

    private var isCurrent: Bool {
        guard let currentTrack = player.currentTrack else { return false }
        switch item.content {
        case .playlist:
            return false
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

    private func playbackAction() {
        guard isCurrent else {
            play()
            return
        }
        if !player.isPlaying, player.progress >= 0.999 {
            player.restartCurrentTrack()
        } else {
            player.toggle()
        }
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
