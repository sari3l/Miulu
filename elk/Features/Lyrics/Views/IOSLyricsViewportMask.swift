#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    @Entry var iosLyricsBottomClearance: CGFloat = 0
}

/// Only fades text alpha; the lyrics and controls share the player's backdrop.
struct IOSLyricsViewportMask: View {
    @Environment(\.iosLyricsBottomClearance) private var bottomClearance

    var body: some View {
        GeometryReader { geometry in
            let visibleEnd = max(0, 1 - bottomClearance / max(geometry.size.height, 1))
            let topFadeEnd = min(0.18, visibleEnd / 2)
            let bottomFadeStart = max(topFadeEnd, visibleEnd - 0.22)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: topFadeEnd),
                    .init(color: .black, location: bottomFadeStart),
                    .init(color: .clear, location: visibleEnd),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}
#endif
