import SwiftUI

private enum RemotePlaylistPlaybackPhase: Equatable {
    case idle
    case loading
    case failed(String)
}

struct RemotePlaylistPlayableCard: View {
    let playlist: MusicPlaylistSnapshot
    let playPlaylist: (MusicPlaylistSnapshot, PlaybackIntent) async throws -> Void

    @Environment(PlayerController.self) private var player
    @State private var phase: RemotePlaylistPlaybackPhase = .idle

    var body: some View {
        PlayableMediaCard(
            title: playlist.title,
            subtitle: subtitle,
            seed: playlist.id,
            url: playlist.artworkURL,
            navigationValue: Optional<Route>.none,
            playbackState: playbackState,
            playbackAction: startPlayback
        )
        .help(helpText)
    }

    private var playbackState: MediaCardPlaybackState {
        if phase == .loading { return .loading }
        guard isCurrent else { return .idle }
        if player.isResolving { return .loading }
        return player.isPlaying ? .playing : .paused
    }

    private var subtitle: String {
        switch phase {
        case .loading:
            "正在加载歌曲…"
        case .failed:
            "播放失败，点击重试"
        case .idle:
            playlist.subtitle.isEmpty
                ? "\(playlist.trackCount) 首"
                : playlist.subtitle
        }
    }

    private var helpText: String {
        if case .failed(let message) = phase { return message }
        return playbackState.isPlaying
            ? "暂停\(playlist.title)"
            : "播放\(playlist.title)"
    }

    private func startPlayback() {
        guard phase != .loading else { return }
        if isCurrent {
            if !player.isPlaying, player.progress >= 0.999 {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        phase = .loading
        let intent = player.beginPlaybackIntent()
        Task {
            do {
                try await playPlaylist(playlist, intent)
                phase = .idle
            } catch is CancellationError {
                phase = .idle
            } catch {
                guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else {
                    phase = .idle
                    return
                }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private var isCurrent: Bool {
        player.queueOriginRemotePlaylistID == playlist.id
    }
}
