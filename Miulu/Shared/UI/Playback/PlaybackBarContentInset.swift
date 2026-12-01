import SwiftUI

extension EnvironmentValues {
    @Entry var playbackBarBottomClearance: CGFloat = 0
}

/// Apply inside each navigation page: an inset outside NavigationStack can be
/// lost when macOS installs a pushed destination's scroll view.
struct PlaybackBarContentInset: ViewModifier {
    @Environment(\.playbackBarBottomClearance) private var clearance

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: clearance)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
