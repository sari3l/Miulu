/// A recording is exhausted only after every available playback route fails.
/// Device audio failures and an explicit pause must keep the current selection.
nonisolated enum PlaybackFailurePolicy {
    enum Reason: Sendable {
        case sourcesExhausted
        case audioSession
    }

    static func shouldAutoAdvance(
        isPlaying: Bool,
        reason: Reason
    ) -> Bool {
        isPlaying && reason == .sourcesExhausted
    }

    /// Returns only the following queue index. Reaching the end never wraps.
    static func nextQueueIndex(after currentIndex: Int, queueCount: Int) -> Int? {
        guard currentIndex >= 0, currentIndex < queueCount else { return nil }
        let nextIndex = currentIndex + 1
        return nextIndex < queueCount ? nextIndex : nil
    }
}
