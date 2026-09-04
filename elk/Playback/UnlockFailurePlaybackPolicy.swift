nonisolated enum PlaybackPreferences {
    static let autoAdvanceAfterUnlockFailureStorageKey =
        "elk.playback.autoAdvanceAfterUnlockFailure.v1"
    static let autoAdvanceAfterUnlockFailureDefault = false
}

/// Pure policy for deciding whether an unlock playback failure should advance
/// within the current queue.
nonisolated enum UnlockFailurePlaybackPolicy {
    static func shouldAutoAdvance(
        isEnabled: Bool,
        failedRoute: PlaybackRoute?
    ) -> Bool {
        isEnabled && failedRoute == .unlock
    }

    /// Returns only the following queue index. Reaching the end never wraps.
    static func nextQueueIndex(after currentIndex: Int, queueCount: Int) -> Int? {
        guard currentIndex >= 0, currentIndex < queueCount else { return nil }
        let nextIndex = currentIndex + 1
        return nextIndex < queueCount ? nextIndex : nil
    }
}
