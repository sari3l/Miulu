#if os(iOS) || os(macOS)
import Foundation
import MediaPlayer
import AVFoundation
import SwiftData
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Owns the system transport command registrations for the lifetime of the player.
@MainActor
final class SystemMediaControls {
    private weak var player: PlayerController?
    private let urlCommandCenter: MPRemoteCommandCenter
    private var commandCenter: MPRemoteCommandCenter {
#if os(iOS)
        player?.activeEngineKind == .appleMusic ? .shared() : urlCommandCenter
#else
        urlCommandCenter
#endif
    }
#if os(iOS)
    // A single player-bound session supplies the system Lock Screen, Control
    // Center and Dynamic Island. Its lifetime must match the audio player.
    private let session: MPNowPlayingSession
    private var isActivatingSession = false
#if MIULU_SYSTEM_MEDIA_TEST
    private let mediaSuggestions = SystemMediaSuggestions(donateInteraction: { _ in })
#else
    private let mediaSuggestions = SystemMediaSuggestions()
#endif
#endif
    private let nowPlayingInfoCenter: MPNowPlayingInfoCenter
    private var commandTargets: [(command: MPRemoteCommand, target: Any)] = []
    private var libraryObserver: NSObjectProtocol?
    private var savedTrackState: SavedTrackState?
    private lazy var artworkLoader = NowPlayingArtworkLoader(load: Self.loadArtwork) { [weak self] in
        self?.refresh()
    }

    init(player: PlayerController) {
        self.player = player
#if os(iOS)
        let session = MPNowPlayingSession(players: player.routePlayers)
        self.session = session
        urlCommandCenter = session.remoteCommandCenter
        // Automix owns two players, including an empty/prewarming standby.
        // Publish the controller's selected item explicitly so the standby
        // cannot replace the Lock Screen's metadata or paused timeline.
        session.automaticallyPublishesNowPlayingInfo = false
        nowPlayingInfoCenter = session.nowPlayingInfoCenter
#else
        urlCommandCenter = .shared()
        nowPlayingInfoCenter = .default()
#endif

        registerCommands(for: urlCommandCenter, native: false)
#if os(iOS)
        registerCommands(for: .shared(), native: true)
#endif
        libraryObserver = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshAfterLibrarySave() }
        }
        refresh()
    }

    deinit {
        for registration in commandTargets {
            registration.command.removeTarget(registration.target)
        }
        if let libraryObserver { NotificationCenter.default.removeObserver(libraryObserver) }
    }

    func refresh() {
        guard let player, let track = player.currentTrack else {
            savedTrackState = nil
            _ = artworkLoader.artwork(for: nil)
            setTransportCommandsEnabled(false)
#if os(iOS)
            player?.routePlayer.currentItem?.nowPlayingInfo = nil
#endif
            nowPlayingInfoCenter.nowPlayingInfo = nil
#if os(macOS)
            nowPlayingInfoCenter.playbackState = .stopped
#endif
            return
        }

        let state = SavedTrackState(track)
        savedTrackState = state

        setTransportCommandsEnabled(true)

        // Playback intent includes buffering: pause must remain available even
        // when no audio is advancing yet.
        commandCenter.playCommand.isEnabled = !player.isPlaying
        commandCenter.pauseCommand.isEnabled = player.isPlaying
        commandCenter.nextTrackCommand.isEnabled = player.queue.count > 1 || !player.autoplayQueue.isEmpty
        commandCenter.previousTrackCommand.isEnabled = !player.queue.isEmpty
        commandCenter.changePlaybackPositionCommand.isEnabled = player.canSeek
        commandCenter.likeCommand.isEnabled = player.canFavoriteCurrentTrack
        commandCenter.likeCommand.isActive = state.isFavorite
        commandCenter.likeCommand.localizedTitle = state.isFavorite ? "取消收藏" : "收藏歌曲"
        commandCenter.likeCommand.localizedShortTitle = state.isFavorite ? "取消收藏" : "收藏"

#if os(iOS)
        // MusicKit publishes its own media session. Its transport commands still
        // route through Miulu so Next can cross into another provider.
        if player.activeEngineKind == .appleMusic {
            if player.isPlaybackActive {
                mediaSuggestions.donate(track: track, artwork: artworkLoader.artwork(for: track.coverURL))
            }
            nowPlayingInfoCenter.nowPlayingInfo = nil
            return
        }
        // Audio-session activation is deliberately deferred until playback.
        // Promote after the engine starts, when the session becomes eligible.
        if player.isPlaybackActive, !session.isActive, !isActivatingSession {
            isActivatingSession = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.session.becomeActiveIfPossible()
                self.isActivatingSession = false
            }
        }
        // A track can change while its old item is still attached. Never label
        // the outgoing audio with the next song's title or cover.
        guard let item = player.routePlayer.currentItem else {
            nowPlayingInfoCenter.nowPlayingInfo = nil
            return
        }
        guard item.nowPlayingInfo?[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String
                == track.localID.uuidString else { return }
#endif
        var info = metadata(for: track)
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player.currentTime.isFinite ? max(0, player.currentTime) : 0.0
        info[MPNowPlayingInfoPropertyPlaybackRate] = player.isPlaybackActive ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        if player.duration.isFinite, player.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = player.duration
        }
        nowPlayingInfoCenter.nowPlayingInfo = info
#if os(iOS)
        if player.isPlaybackActive {
            mediaSuggestions.donate(track: track, artwork: info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        }
#endif
#if os(macOS)
        nowPlayingInfoCenter.playbackState = player.isPlaying ? .playing : .paused
#endif
    }

#if MIULU_SYSTEM_MEDIA_TEST
    var publishedInfoForTesting: [String: Any]? { nowPlayingInfoCenter.nowPlayingInfo }
#endif

    private func refreshAfterLibrarySave() {
        let state = player?.currentTrack.map(SavedTrackState.init)
        guard state != savedTrackState else { return }
        refresh()
    }

    private struct SavedTrackState: Equatable {
        let id: UUID
        let title: String
        let artist: String
        let album: String
        let artwork: String?
        let isFavorite: Bool

        init(_ track: Track) {
            id = track.localID
            title = track.name
            artist = track.artistName
            album = track.albumName
            artwork = track.coverURL
            isFavorite = track.isFavorite
        }
    }

    /// Bind an item to its track before attachment. refresh() uses this identity
    /// to avoid relabelling outgoing audio during a track or quality change.
    func prepare(_ item: AVPlayerItem, for track: Track) {
#if os(iOS)
        item.nowPlayingInfo = metadata(for: track)
#endif
    }

    private func metadata(for track: Track) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: MusicDisplayText.simplified(track.name),
            MPMediaItemPropertyArtist: MusicDisplayText.simplified(track.artistName),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyExternalContentIdentifier: track.localID.uuidString,
        ]

        if !track.albumName.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = MusicDisplayText.simplified(track.albumName)
        }
        if let artwork = artworkLoader.artwork(for: track.coverURL) {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        if let player, player.queue.indices.contains(player.queueIndex) {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = player.queueIndex
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = player.queue.count
        }

        return info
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

    private func registerCommands(for commandCenter: MPRemoteCommandCenter, native: Bool) {
        register(commandCenter.togglePlayPauseCommand) { player in
            guard Self.acceptsCommand(player, native: native) else { return }
            player.toggle()
        }
        register(commandCenter.playCommand) { player in
            guard Self.acceptsCommand(player, native: native) else { return }
            player.resume()
        }
        register(commandCenter.pauseCommand) { player in
            guard Self.acceptsCommand(player, native: native) else { return }
            player.pause()
        }
        register(commandCenter.nextTrackCommand) { player in
            guard Self.acceptsCommand(player, native: native) else { return }
            player.next()
        }
        register(commandCenter.previousTrackCommand) { player in
            guard Self.acceptsCommand(player, native: native) else { return }
            player.previous()
        }
        register(commandCenter.likeCommand) { player in
            guard Self.acceptsCommand(player, native: native) else { return }
            player.toggleCurrentTrackFavorite()
        }
        let seekCommand = commandCenter.changePlaybackPositionCommand
        let target = seekCommand.addTarget { [weak player] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent,
                  event.positionTime.isFinite else { return .commandFailed }
            guard let player else { return .noActionableNowPlayingItem }
            let position = event.positionTime
            Task { @MainActor in
                if Self.acceptsCommand(player, native: native) { player.seek(position) }
            }
            return .success
        }
        commandTargets.append((seekCommand, target))
    }

    private static func acceptsCommand(_ player: PlayerController, native: Bool) -> Bool {
#if os(iOS)
        (player.activeEngineKind == .appleMusic) == native
#else
        true
#endif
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
#if os(iOS)
        let inactive = player?.activeEngineKind == .appleMusic ? urlCommandCenter : MPRemoteCommandCenter.shared()
        setTransportCommandsEnabled(false, on: inactive)
#endif
        setTransportCommandsEnabled(isEnabled, on: commandCenter)
    }

    private func setTransportCommandsEnabled(_ isEnabled: Bool, on commandCenter: MPRemoteCommandCenter) {
        commandCenter.togglePlayPauseCommand.isEnabled = isEnabled
        commandCenter.playCommand.isEnabled = isEnabled
        commandCenter.pauseCommand.isEnabled = isEnabled
        commandCenter.nextTrackCommand.isEnabled = isEnabled
        commandCenter.previousTrackCommand.isEnabled = isEnabled
        commandCenter.changePlaybackPositionCommand.isEnabled = isEnabled
        commandCenter.likeCommand.isEnabled = isEnabled
    }
}
#endif
