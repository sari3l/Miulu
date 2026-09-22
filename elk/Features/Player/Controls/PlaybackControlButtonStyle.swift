import SwiftUI

enum PlaybackControlMotion {
    static let stateChange = Animation.easeInOut(duration: 0.18)
    static let panel = Animation.easeInOut(duration: 0.24)
}

/// Press feedback stays on the label; playback actions still run immediately.
struct PlaybackControlButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = isEnabled && configuration.isPressed
        configuration.label
            .scaleEffect(isPressed && !reduceMotion ? 0.9 : 1)
            .opacity(isPressed ? 0.65 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressed)
    }
}

private struct PlaybackControlTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let symbol: String
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .contentTransition(
                reduceMotion ? .identity : .symbolEffect(.replace, options: .speed(1.5))
            )
            .animation(reduceMotion ? nil : PlaybackControlMotion.stateChange, value: symbol)
            .animation(reduceMotion ? nil : PlaybackControlMotion.stateChange, value: isActive)
    }
}

extension View {
    /// Apply to the icon after its color, keeping time/progress updates outside
    /// the animation transaction and preserving the control's identity.
    func playbackControlTransition(symbol: String, isActive: Bool = false) -> some View {
        modifier(PlaybackControlTransition(symbol: symbol, isActive: isActive))
    }
}
