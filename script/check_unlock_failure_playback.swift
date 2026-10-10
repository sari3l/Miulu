@main
struct UnlockFailurePlaybackProbe {
    static func main() throws {
        guard !PlaybackFailurePolicy.shouldAutoAdvance(
            isPlaying: false,
            reason: .sourcesExhausted
        ),
        !PlaybackFailurePolicy.shouldAutoAdvance(
            isPlaying: true,
            reason: .audioSession
        ),
        PlaybackFailurePolicy.shouldAutoAdvance(
            isPlaying: true,
            reason: .sourcesExhausted
        ),
        PlaybackFailurePolicy.nextQueueIndex(after: 0, queueCount: 3) == 1,
        PlaybackFailurePolicy.nextQueueIndex(after: 1, queueCount: 3) == 2,
        PlaybackFailurePolicy.nextQueueIndex(after: 2, queueCount: 3) == nil,
        PlaybackFailurePolicy.nextQueueIndex(after: -1, queueCount: 3) == nil,
        PlaybackFailurePolicy.nextQueueIndex(after: 0, queueCount: 0) == nil,
        PlaybackFailurePolicy.nextQueueIndex(after: 3, queueCount: 3) == nil,
        PlaybackFailurePolicy.nextQueueIndex(after: 42, queueCount: 3) == nil,
        PlaybackFailurePolicy.nextQueueIndex(after: .max, queueCount: 3) == nil else {
            throw ProbeError.policyRegression
        }

        // Loop modes are deliberately not policy inputs: the helper can only
        // return the strict following index, and never wraps at the queue end.
        print("Exhausted-source playback policy: advance while playing, preserve pause/audio-session failures, never wrap: ok")
    }

    private enum ProbeError: Error {
        case policyRegression
    }
}
