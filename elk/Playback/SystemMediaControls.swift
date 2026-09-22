#if os(iOS) || os(macOS)
import Foundation
import MediaPlayer

/// Owns the system transport command registrations for the lifetime of the player.
final class SystemMediaControls {
    private weak var player: PlayerController?
    private let commandCenter: MPRemoteCommandCenter
    private let nowPlayingInfoCenter: MPNowPlayingInfoCenter
    private var commandTargets: [(command: MPRemoteCommand, target: Any)] = []

    init(
        player: PlayerController,
        commandCenter: MPRemoteCommandCenter = .shared(),
        nowPlayingInfoCenter: MPNowPlayingInfoCenter = .default()
    ) {
        self.player = player
        self.commandCenter = commandCenter
        self.nowPlayingInfoCenter = nowPlayingInfoCenter

        registerCommands()
        refresh()
    }

    deinit {
        for registration in commandTargets {
            registration.command.removeTarget(registration.target)
        }
    }

    func refresh() {
        guard let player, let track = player.currentTrack else {
            setTransportCommandsEnabled(false)
            nowPlayingInfoCenter.nowPlayingInfo = nil
            nowPlayingInfoCenter.playbackState = .stopped
            return
        }

        setTransportCommandsEnabled(true)

        let isActuallyPlaying = player.routePlayer.timeControlStatus == .playing
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: MusicDisplayText.simplified(track.name),
            MPMediaItemPropertyArtist: MusicDisplayText.simplified(track.artistName),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isActuallyPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyExternalContentIdentifier: track.localID.uuidString,
        ]

        if !track.albumName.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = MusicDisplayText.simplified(track.albumName)
        }
        if player.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = player.duration
        }
        if player.queue.indices.contains(player.queueIndex) {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = player.queueIndex
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = player.queue.count
        }

        nowPlayingInfoCenter.nowPlayingInfo = info
        nowPlayingInfoCenter.playbackState = player.isPlaying ? .playing : .paused
    }

    private func registerCommands() {
        register(commandCenter.togglePlayPauseCommand) { player in
            player.toggle()
        }
        register(commandCenter.playCommand) { player in
            player.resume()
        }
        register(commandCenter.pauseCommand) { player in
            player.pause()
        }
        register(commandCenter.nextTrackCommand) { player in
            player.next()
        }
        register(commandCenter.previousTrackCommand) { player in
            player.previous()
        }
    }

    private func register(
        _ command: MPRemoteCommand,
        action: @escaping @MainActor (PlayerController) -> Void
    ) {
        let target = command.addTarget { [weak player] _ in
            guard let player else {
                return .noActionableNowPlayingItem
            }
            Task { @MainActor in
                action(player)
            }
            return .success
        }
        commandTargets.append((command, target))
    }

    private func setTransportCommandsEnabled(_ isEnabled: Bool) {
        commandCenter.togglePlayPauseCommand.isEnabled = isEnabled
        commandCenter.playCommand.isEnabled = isEnabled
        commandCenter.pauseCommand.isEnabled = isEnabled
        commandCenter.nextTrackCommand.isEnabled = isEnabled
        commandCenter.previousTrackCommand.isEnabled = isEnabled
    }
}
#endif
