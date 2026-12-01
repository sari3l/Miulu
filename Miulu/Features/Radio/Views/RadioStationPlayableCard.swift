import SwiftUI

private enum RadioStationPlaybackPhase: Equatable {
    case idle
    case loading
    case failed(message: String, requiresLogin: Bool)
}

struct RadioStationPlayableCard: View {
    let station: MusicRadioStationSnapshot
    let contextID: String
    let playStation: (MusicRadioStationSnapshot, PlaybackIntent) async throws -> Void
    let login: () -> Void

    @Environment(PlayerController.self) private var player
    @State private var phase: RadioStationPlaybackPhase = .idle
    @State private var requestID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PlayableMediaCard(
                title: station.title,
                subtitle: subtitle,
                seed: station.id,
                url: station.artworkURL,
                navigationValue: Optional<Route>.none,
                playbackState: playbackState,
                playbackAction: playbackAction
            )

            if requiresLogin {
                Button(action: login) {
                    Label("登录\(station.source.displayName)", systemImage: "person.crop.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityHint("登录后可重试播放\(station.title)")
            }
        }
        .help(helpText)
        .onChange(of: contextID) {
            requestID = nil
            phase = .idle
        }
    }

    private var playbackState: MediaCardPlaybackState {
        if phase == .loading { return .loading }
        guard isCurrent else { return .idle }
        if player.isResolving { return .loading }
        return player.isPlaying ? .playing : .paused
    }

    private var isCurrent: Bool {
        player.queueOriginRemotePlaylistID == station.id
    }

    private var subtitle: String {
        switch phase {
        case .loading:
            return "正在加载节目…"
        case .failed(_, let requiresLogin):
            return requiresLogin ? "需要登录后播放" : "播放失败，点击重试"
        case .idle:
            if !station.subtitle.isEmpty { return station.subtitle }
            if station.episodeCount > 0 { return "\(station.episodeCount) 期节目" }
            return station.source == .netease ? "播客" : "电台"
        }
    }

    private var requiresLogin: Bool {
        guard case .failed(_, let requiresLogin) = phase else { return false }
        return requiresLogin
    }

    private var helpText: String {
        if case .failed(let message, _) = phase { return message }
        return playbackState.isPlaying
            ? "暂停\(station.title)"
            : "播放\(station.title)"
    }

    private func playbackAction() {
        guard phase != .loading else { return }
        if isCurrent {
            if !player.isPlaying, player.progress >= 0.999 {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        let newRequestID = UUID()
        requestID = newRequestID
        phase = .loading
        let intent = player.beginPlaybackIntent()
        Task { @MainActor in
            do {
                try await playStation(station, intent)
                guard requestID == newRequestID else { return }
                phase = .idle
                requestID = nil
            } catch is CancellationError {
                guard requestID == newRequestID else { return }
                phase = .idle
                requestID = nil
            } catch let error as MusicServiceError {
                guard requestID == newRequestID else { return }
                guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else {
                    phase = .idle
                    requestID = nil
                    return
                }
                phase = .failed(
                    message: error.localizedDescription,
                    requiresLogin: error.requiresRadioLogin
                )
                requestID = nil
            } catch {
                guard requestID == newRequestID else { return }
                guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else {
                    phase = .idle
                    requestID = nil
                    return
                }
                phase = .failed(
                    message: error.localizedDescription,
                    requiresLogin: false
                )
                requestID = nil
            }
        }
    }
}

private extension MusicServiceError {
    var requiresRadioLogin: Bool {
        switch self {
        case .loginRequired, .loginExpired:
            true
        default:
            false
        }
    }
}
