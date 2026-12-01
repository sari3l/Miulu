import Foundation

/// AVKit can request a pause while dismissing PiP. Let its stop callbacks
/// cancel that request before forwarding it to the independent music player.
@MainActor
final class LyricsPictureInPicturePlaybackCommands {
    private let pauseDelay: Duration
    private var pendingPause: Task<Void, Never>?
    private var generation = 0

    init(pauseDelay: Duration = .milliseconds(150)) {
        self.pauseDelay = pauseDelay
    }

    func setPlaying(_ playing: Bool, whileActive: @escaping () -> Bool,
                    apply: @escaping (Bool) -> Void) {
        cancelPendingCommand()
        guard whileActive() else { return }
        if playing {
            apply(true)
            return
        }
        let request = generation
        let delay = pauseDelay
        pendingPause = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, generation == request,
                  whileActive() else { return }
            pendingPause = nil
            apply(false)
        }
    }

    func cancelPendingCommand() {
        generation += 1
        pendingPause?.cancel()
        pendingPause = nil
    }
}
