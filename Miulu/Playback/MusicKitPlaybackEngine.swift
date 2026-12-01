import Foundation
@preconcurrency import MusicKit

@MainActor
final class MusicKitPlaybackEngine: PlaybackEngine {
    let kind = PlaybackEngineKind.appleMusic
    private(set) var isPrepared = false
    var onEvent: ((PlaybackEngineEvent) -> Void)?
    // Lazy access keeps startup and URL-only playback free of MusicKit side effects.
    private lazy var player = ApplicationMusicPlayer.shared
    private var revision = UUID()
    private var operation: Task<Void, Error>?
    private var polling: Task<Void, Never>?
    private var wantsToPlay = false
    private var didPlay = false
    private var didEnd = false
    private var duration: TimeInterval = 0
    private var lastTime: TimeInterval = 0
    private var song: MusicKit.Song?

    func prepare(_ resource: PlaybackResource) async throws {
        guard case .appleMusic(let songID) = resource else { throw PlaybackEngineError.unsupportedResource }
        stop()
        let generation = revision
        let previous = operation
        // Serialize MusicKit mutations. Its async operations can outlive cancellation.
        let task = Task { @MainActor [weak self] in
            _ = try? await previous?.value
            guard let self, self.revision == generation else { throw CancellationError() }
            try AppleMusicAccessError.requireAuthorization()
            let song: MusicKit.Song?
            if songID.hasPrefix("library:") {
                var request = MusicLibraryRequest<MusicKit.Song>()
                request.filter(matching: \.id, equalTo: MusicItemID(String(songID.dropFirst("library:".count))))
                request.limit = 1
                song = try await request.response().items.first
            } else {
                guard try await MusicSubscription.current.canPlayCatalogContent else {
                    throw AppleMusicAccessError.subscriptionRequired
                }
                let request = MusicCatalogResourceRequest<MusicKit.Song>(matching: \.id, equalTo: MusicItemID(songID))
                song = try await request.response().items.first
            }
            guard self.revision == generation else { throw CancellationError() }
            guard let song, song.playParameters != nil else {
                throw AppleMusicAccessError.songUnavailable
            }
            self.duration = song.duration ?? 0
            self.song = song
            self.player.state.repeatMode = MusicKit.MusicPlayer.RepeatMode.none
            self.player.state.shuffleMode = .off
            self.player.queue = ApplicationMusicPlayer.Queue(for: [song])
            do {
                try await self.player.prepareToPlay()
            } catch {
                if self.revision == generation { self.player.stop() }
                throw error
            }
            guard self.revision == generation else {
                self.player.stop()
                throw CancellationError()
            }
            self.isPrepared = true
            self.startPolling(generation: generation)
        }
        operation = task
        try await task.value
    }

    func play() async throws {
        if didEnd { seek(to: 0) }
        let generation = revision
        let previous = operation
        wantsToPlay = true
        didEnd = false
        let task = Task { @MainActor [weak self] in
            _ = try? await previous?.value
            guard let self, self.revision == generation, self.wantsToPlay else { throw CancellationError() }
            try await self.player.play()
            if self.revision != generation { self.player.stop(); throw CancellationError() }
            if !self.wantsToPlay { self.player.pause() }
        }
        operation = task
        try await task.value
    }

    func pause() {
        wantsToPlay = false
        player.pause()
    }

    func stop() {
        revision = UUID()
        wantsToPlay = false
        isPrepared = false
        didPlay = false
        didEnd = false
        lastTime = 0
        song = nil
        polling?.cancel()
        polling = nil
        player.stop()
    }

    func seek(to time: TimeInterval) {
        guard isPrepared, time.isFinite else { return }
        if didEnd, let song {
            player.queue = ApplicationMusicPlayer.Queue(for: [song])
            didPlay = false
        }
        lastTime = duration > 0 ? min(max(time, 0), duration) : max(time, 0)
        didEnd = false
        player.playbackTime = lastTime
    }

    private func startPolling(generation: UUID) {
        polling?.cancel()
        polling = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.revision == generation else { return }
                self.publishProgress()
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
            }
        }
    }

    private func publishProgress() {
        guard !didEnd else { return }
        let state = player.state.playbackStatus
        let playing = state == .playing
        let time = player.playbackTime
        if playing { didPlay = true }
        // A single-item MusicKit queue ends before Miulu chooses the next provider.
        let reachedEnd = duration > 0 && max(lastTime, time) >= max(duration - 0.5, 0)
        if wantsToPlay, didPlay, !didEnd, !playing,
           (state == .stopped || state == .paused), reachedEnd {
            didEnd = true
            wantsToPlay = false
            lastTime = duration
            onEvent?(.progress(time: duration, duration: duration, isPlaying: false))
            onEvent?(.ended)
            return
        }
        if wantsToPlay, didPlay, state == .paused {
            wantsToPlay = false
            onEvent?(.pausedExternally)
        } else if wantsToPlay, didPlay, state == .stopped {
            wantsToPlay = false
            onEvent?(.failed("Apple Music 播放意外停止"))
            return
        }
        if time.isFinite { lastTime = max(time, 0) }
        onEvent?(.progress(time: lastTime, duration: duration, isPlaying: playing))
    }
}
