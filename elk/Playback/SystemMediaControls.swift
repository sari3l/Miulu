#if os(iOS) || os(macOS)
import Foundation
import MediaPlayer
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Owns the system transport command registrations for the lifetime of the player.
@MainActor
final class SystemMediaControls {
    private weak var player: PlayerController?
    private let commandCenter: MPRemoteCommandCenter
    private let nowPlayingInfoCenter: MPNowPlayingInfoCenter
    private var commandTargets: [(command: MPRemoteCommand, target: Any)] = []
    private lazy var artworkLoader = NowPlayingArtworkLoader(load: Self.loadArtwork) { [weak self] in
        self?.refresh()
    }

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
            _ = artworkLoader.artwork(for: nil)
            setTransportCommandsEnabled(false)
            nowPlayingInfoCenter.nowPlayingInfo = nil
            nowPlayingInfoCenter.playbackState = .stopped
            return
        }

        setTransportCommandsEnabled(true)

        let isActuallyPlaying = player.routePlayer.timeControlStatus == .playing
        commandCenter.playCommand.isEnabled = !isActuallyPlaying
        commandCenter.pauseCommand.isEnabled = isActuallyPlaying
        commandCenter.nextTrackCommand.isEnabled = player.queue.count > 1
        commandCenter.previousTrackCommand.isEnabled = player.queue.count > 1 || player.currentTime > 0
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
        if let artwork = artworkLoader.artwork(for: track.coverURL) {
            info[MPMediaItemPropertyArtwork] = artwork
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

    private static func loadArtwork(reference: String) async -> MPMediaItemArtwork? {
        guard let request = ArtworkImageRequest(reference: reference, targetSize: 800, displayScale: 1) else {
            return nil
        }
        let pipeline = ArtworkImagePipeline.shared
        let decoded: CGImage
        if let cached = pipeline.cachedImage(for: request) {
            decoded = cached
        } else {
            do {
                let data: Data
                if let request = PyncmdArtworkRequest(reference: request.reference) {
                    data = try await PyncmdArtworkCache.shared.data(for: request)
                } else if let url = URL(string: request.reference) {
                    data = try await RemoteArtworkCache.shared.data(for: url)
                } else {
                    return nil
                }
                try Task.checkCancellation()
                guard let image = await pipeline.image(data: data, for: request) else { return nil }
                try Task.checkCancellation()
                decoded = image
            } catch {
                // Missing artwork must never prevent audio or transport updates.
                return nil
            }
        }
#if os(iOS)
        let image = UIImage(cgImage: decoded)
#else
        let image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
#endif
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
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
