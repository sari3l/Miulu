import SwiftUI

/// A small trailing displacement layered over the real scroll animation.
/// The two tracks settle at equal values, so there is no
/// end-of-animation scroll jump or timer-driven reset.
nonisolated struct LyricsScrollWave {
    private(set) var displacement: CGFloat = 0
    private(set) var incomingIndex: Int?
    private(set) var direction = 1

    static let duration: TimeInterval = 0.35
    static let delayStep: TimeInterval = 0.03
    static let maximumDelay: TimeInterval = 0.09

    mutating func advance(travel: CGFloat, from oldIndex: Int, to newIndex: Int) {
        guard travel.isFinite, oldIndex != newIndex else { return }
        // Keep the target cumulative: dense lyrics retarget the animations
        // from their current presentation instead of resetting to zero.
        displacement += travel
        incomingIndex = newIndex
        direction = newIndex > oldIndex ? 1 : -1
    }

    func delay(for index: Int) -> TimeInterval {
        guard let incomingIndex else { return 0 }
        let distance = max(0, (index - incomingIndex) * direction)
        return min(Double(distance) * Self.delayStep, Self.maximumDelay)
    }
}

nonisolated struct LyricsWaveOffsets {
    var scroll: CGFloat
    var row: CGFloat

    var displacement: CGFloat { scroll - row }
}

nonisolated struct LyricsWaveKeyframes: Keyframes {
    let target: CGFloat
    let delay: TimeInterval
    let current: LyricsWaveOffsets

    var body: some Keyframes<LyricsWaveOffsets> {
        let spring = Spring(duration: LyricsScrollWave.duration, bounce: 0)
        KeyframeTrack(\.scroll) {
            SpringKeyframe(target, spring: spring)
        }
        KeyframeTrack(\.row) {
            if delay > 0 {
                LinearKeyframe(current.row, duration: delay)
                SpringKeyframe(target, spring: spring)
            } else {
                // A zero-duration linear keyframe produces invalid positions.
                SpringKeyframe(target, spring: spring)
            }
        }
    }
}

#if os(iOS)
struct IOSLyricsScrollWaveModifier: ViewModifier {
    @State private var initialOffsets: LyricsWaveOffsets
    let lineIndex: Int
    let wave: LyricsScrollWave
    let reduceMotion: Bool

    init(lineIndex: Int, wave: LyricsScrollWave, reduceMotion: Bool) {
        self.lineIndex = lineIndex
        self.wave = wave
        self.reduceMotion = reduceMotion
        // Seed once when a lazy row appears. Updating initialValue with every
        // target would restart the animator at its destination and erase lag.
        _initialOffsets = State(initialValue: LyricsWaveOffsets(
            scroll: wave.displacement, row: wave.displacement
        ))
    }

    func body(content: Content) -> some View {
        let target = wave.displacement
        let delay = wave.delay(for: lineIndex)
        content.keyframeAnimator(
            initialValue: initialOffsets,
            trigger: target
        ) { content, offsets in
            content.modifier(
                LyricsWaveTranslation(y: reduceMotion || wave.incomingIndex == nil
                    ? 0 : offsets.displacement)
                    .ignoredByLayout()
            )
        } keyframes: { current in
            LyricsWaveKeyframes(target: target, delay: delay, current: current)
        }
    }
}

/// Apply the difference as one render transform, so opposite layout offsets
/// cannot cancel the stagger before animation interpolation.
nonisolated private struct LyricsWaveTranslation: GeometryEffect {
    var y: CGFloat

    var animatableData: CGFloat {
        get { y }
        set { y = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: y))
    }
}
#endif
