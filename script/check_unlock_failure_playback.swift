nonisolated enum PlaybackRoute: Equatable, Sendable {
    case official
    case unlock
}

@main
struct UnlockFailurePlaybackProbe {
    static func main() throws {
        guard PlaybackPreferences.autoAdvanceAfterUnlockFailureDefault == false,
        !UnlockFailurePlaybackPolicy.shouldAutoAdvance(
            isEnabled: false,
            failedRoute: .unlock
        ),
        !UnlockFailurePlaybackPolicy.shouldAutoAdvance(
            isEnabled: true,
            failedRoute: .official
        ),
        !UnlockFailurePlaybackPolicy.shouldAutoAdvance(
            isEnabled: true,
            failedRoute: nil
        ),
        UnlockFailurePlaybackPolicy.shouldAutoAdvance(
            isEnabled: true,
            failedRoute: .unlock
        ),
        UnlockFailurePlaybackPolicy.nextQueueIndex(after: 0, queueCount: 3) == 1,
        UnlockFailurePlaybackPolicy.nextQueueIndex(after: 1, queueCount: 3) == 2,
        UnlockFailurePlaybackPolicy.nextQueueIndex(after: 2, queueCount: 3) == nil,
        UnlockFailurePlaybackPolicy.nextQueueIndex(after: -1, queueCount: 3) == nil,
        UnlockFailurePlaybackPolicy.nextQueueIndex(after: 0, queueCount: 0) == nil,
        UnlockFailurePlaybackPolicy.nextQueueIndex(after: 3, queueCount: 3) == nil,
        UnlockFailurePlaybackPolicy.nextQueueIndex(after: 42, queueCount: 3) == nil,
        UnlockFailurePlaybackPolicy.nextQueueIndex(after: .max, queueCount: 3) == nil else {
            throw ProbeError.policyRegression
        }

        // Loop modes are deliberately not policy inputs: the helper can only
        // return the strict following index, and never wraps at the queue end.
        print("Unlock failure playback policy probe: ok")
    }

    private enum ProbeError: Error {
        case policyRegression
    }
}
