import AVFoundation
import Foundation
import Observation

/// A short-lived audio overlay. It never owns the library, main queue or history.
@MainActor @Observable
final class PlaybackAudition {
    private(set) var track: Track?
    private(set) var isLoading = false
    private(set) var isPlaying = false
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var notificationObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var completion: ((String?) -> Void)?

    func start(_ track: Track, volume: Double,
               resolve: @escaping @MainActor () async throws -> URL,
               completion: @escaping @MainActor (String?) -> Void) {
        stop()
        self.track = track
        self.completion = completion
        isLoading = true
        player.volume = Float(volume)
        let token = revision
        task = Task { [weak self] in
            do {
                let url = try await resolve()
                try Task.checkCancellation()
                let asset = AVURLAsset(url: url)
                guard try await asset.load(.isPlayable) else { throw PlaybackEngineError.unplayable }
                try Task.checkCancellation()
#if os(iOS)
                try await IOSAudioSessionActivation.shared.activate()
#endif
                try Task.checkCancellation()
                guard let self, self.revision == token else { return }
                self.load(AVPlayerItem(asset: asset), token: token)
            } catch {
                guard let self, self.revision == token, !Task.isCancelled else { return }
                self.finish(error.localizedDescription)
            }
        }
    }

    func stop() {
        revision = UUID()
        task?.cancel()
        task = nil
        completion = nil
        statusObserver = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
        notificationObservers.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
        track = nil
        isLoading = false
        isPlaying = false
    }

    private func load(_ item: AVPlayerItem, token: UUID) {
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let failed = item.status == .failed
            let message = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.revision == token else { return }
                if failed { self.finish(message ?? "试听音频暂时无法播放") }
            }
        }
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { [weak self] event in
                let failed = event.name == AVPlayerItem.failedToPlayToEndTimeNotification
                MainActor.assumeIsolated {
                    guard let self, self.revision == token else { return }
                    self.finish(failed ? "试听音频播放失败" : nil)
                }
            }
            notificationObservers.append(observer)
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.revision == token else { return }
                self.isPlaying = self.player.timeControlStatus == .playing
                if self.isPlaying { self.isLoading = false }
                if time.seconds >= 30 { self.finish(nil) }
            }
        }
        player.replaceCurrentItem(with: item)
        player.play()
    }

    private func finish(_ error: String?) {
        let completion = completion
        stop()
        completion?(error)
    }

#if DEBUG || MIULU_PLAYBACK_INTENT_TEST
    var playerForTesting: AVPlayer { player }
#endif
}
