import SwiftUI

@main
struct LyricsFollowChecks {
    static func main() {
        var follow = LyricsScrollFollowState()

        // A lyric tap can arrive on either side of the button's seek action.
        for seekBeforeTracking in [false, true] {
            if seekBeforeTracking { follow.resumeAutomatically() }
            precondition(follow.scrollPhaseChanged(from: .idle, to: .tracking) == .none)
            precondition(!follow.isManuallyBrowsing, "Touching a lyric must not suspend follow")
            if !seekBeforeTracking { follow.resumeAutomatically() }
            precondition(follow.scrollPhaseChanged(from: .tracking, to: .idle) == .resumeImmediately)
            precondition(!follow.isScrollInFlight && !follow.isManuallyBrowsing)
        }

        // A tap interrupting catch-up should reissue the current line's position.
        precondition(follow.scrollPhaseChanged(from: .animating, to: .tracking) == .none)
        precondition(follow.scrollPhaseChanged(from: .tracking, to: .idle) == .resumeImmediately)

        // Real drags suspend following through deceleration, then start a fresh deadline.
        _ = follow.scrollPhaseChanged(from: .idle, to: .tracking)
        precondition(follow.scrollPhaseChanged(from: .tracking, to: .interacting) == .suspend)
        let dragTrigger = follow.resumeTrigger
        precondition(!follow.canResume(after: dragTrigger))
        precondition(follow.scrollPhaseChanged(from: .interacting, to: .decelerating) == .suspend)
        precondition(!follow.canResume(after: follow.resumeTrigger))
        _ = follow.scrollPhaseChanged(from: .decelerating, to: .idle)
        let idleTrigger = follow.resumeTrigger
        precondition(!follow.canResume(after: dragTrigger), "Old resume tasks must be invalidated")
        precondition(follow.canResume(after: idleTrigger))

        // Holding again during the delay must prevent a jump under the finger.
        _ = follow.scrollPhaseChanged(from: .idle, to: .tracking)
        precondition(!follow.canResume(after: idleTrigger))
        precondition(!follow.canResume(after: follow.resumeTrigger))
        _ = follow.scrollPhaseChanged(from: .tracking, to: .idle)
        precondition(follow.canResume(after: follow.resumeTrigger))
        follow.resumeAutomatically()
        precondition(!follow.isManuallyBrowsing && !follow.isScrollInFlight)
        precondition(!follow.canResume(after: follow.resumeTrigger))

        // A seek during browsing immediately releases manual mode and cancels its deadline.
        _ = follow.scrollPhaseChanged(from: .tracking, to: .interacting)
        _ = follow.scrollPhaseChanged(from: .interacting, to: .idle)
        let beforeSeek = follow.resumeTrigger
        follow.resumeAutomatically()
        _ = follow.scrollPhaseChanged(from: .idle, to: .animating)
        _ = follow.scrollPhaseChanged(from: .animating, to: .idle)
        precondition(!follow.isManuallyBrowsing && !follow.isScrollInFlight)
        precondition(!follow.canResume(after: beforeSeek))

        print("PASS: lyric taps, interrupted animation, seek event ordering, drag/deceleration, held touches and stale resume cancellation")
    }
}
