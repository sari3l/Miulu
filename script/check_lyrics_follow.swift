import SwiftUI

@main
struct LyricsFollowChecks {
    static func main() {
        checkScrollWave()
        checkWaveTimeline()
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

    static func checkScrollWave() {
        var wave = LyricsScrollWave()
        precondition(wave.delay(for: 12) == 0)
        wave.advance(travel: 92, from: 8, to: 9)
        precondition(wave.delay(for: 8) == 0 && wave.delay(for: 9) == 0,
                     "The current lyric must follow immediately")
        precondition(wave.delay(for: 10) > 0)
        precondition(wave.delay(for: 11) > wave.delay(for: 10))
        precondition(wave.delay(for: 100) == LyricsScrollWave.maximumDelay,
                     "Trailing rows must have a bounded stagger")

        // Another line arrives before the first animation finishes. Its target
        // must continue forward instead of snapping the transforms back to zero.
        wave.advance(travel: 140, from: 9, to: 10)
        precondition(wave.displacement == 232)
        precondition(wave.delay(for: 10) == 0 && wave.delay(for: 11) > 0)
        wave.advance(travel: -140, from: 10, to: 9)
        precondition(wave.displacement == 92)
        precondition(wave.delay(for: 10) == 0 && wave.delay(for: 9) == 0)
        precondition(wave.delay(for: 8) > 0,
                     "Backward following must reverse the wave")
        for invalid in [CGFloat.nan, .infinity, -.infinity] {
            wave.advance(travel: invalid, from: 9, to: 10)
            precondition(wave.displacement == 92)
        }
        wave.advance(travel: 100, from: 9, to: 9)
        precondition(wave.displacement == 92)
        wave = LyricsScrollWave()
        precondition(wave.displacement == 0 && wave.delay(for: 8) == 0,
                     "Manual browsing and explicit seeks clear the wave")
        print("PASS: continuous dense-line targets, immediate current line, bounded forward/backward stagger and reset")
    }

    static func checkWaveTimeline() {
        let origin = LyricsWaveOffsets(scroll: 0, row: 0)
        func timeline(_ target: CGFloat, delay: TimeInterval, from current: LyricsWaveOffsets = LyricsWaveOffsets(scroll: 0, row: 0)) -> KeyframeTimeline<LyricsWaveOffsets> {
            KeyframeTimeline(initialValue: current) {
                LyricsWaveKeyframes(target: target, delay: delay, current: current)
            }
        }
        let lead = timeline(112, delay: 0)
        let next = timeline(112, delay: LyricsScrollWave.delayStep)
        let following = timeline(112, delay: LyricsScrollWave.delayStep * 2)
        for time in stride(from: 0.0, through: 1.0, by: 0.01) {
            let value = lead.value(time: time)
            precondition(value.displacement.isFinite && abs(value.displacement) < 0.001,
                         "The current row follows the viewport immediately and must never disappear")
        }
        precondition(next.value(time: 0.02).row == origin.row)
        precondition(next.value(time: 0.045).row > 0 && following.value(time: 0.045).row == 0,
                     "Each trailing row must actually start at its own time")
        precondition(following.value(time: 0.12).displacement > next.value(time: 0.12).displacement + 5,
                     "The rendered offset must retain a visible stagger")
        for track in [lead, next, following] {
            precondition(abs(track.value(time: track.duration).displacement) < 0.001,
                         "Completion must restore exact row spacing")
        }
        let interrupted = next.value(time: 0.12)
        let dense = timeline(224, delay: LyricsScrollWave.delayStep, from: interrupted)
        precondition(abs(dense.value(time: 0).displacement - interrupted.displacement) < 0.001,
                     "Dense lyrics must continue from the rendered position without a reset")
        let backward = timeline(-112, delay: LyricsScrollWave.delayStep)
        precondition(backward.value(time: 0.12).displacement < 0)
        print("PASS: real keyframe timelines preserve per-row onset, dense-line continuity, finite leading positions and settled spacing")
    }
}
