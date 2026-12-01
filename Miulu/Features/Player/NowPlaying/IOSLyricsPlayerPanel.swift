#if os(iOS)
import SwiftUI

/// Keep one full-height lyric viewport while the controls move independently.
struct IOSLyricsPlayerPanel<Controls: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controlsHeight: CGFloat = 0

    let controlsVisible: Bool
    var onTouchChanged: (Bool) -> Void = { _ in }
    var onSwipeDown: () -> Void = {}
    @ViewBuilder let controls: Controls

    var body: some View {
        SynchronizedLyricsView(presentation: .nowPlaying)
            .environment(\.iosLyricsBottomClearance, controlsVisible ? controlsHeight + 12 : 0)
            .background {
                IOSPlaybackTouchObserver(onTouchChanged: onTouchChanged, onSwipeDown: onSwipeDown,
                                         excludedBottomHeight: controlsVisible ? controlsHeight + 12 : 0)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                controls
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        // Buttons and sliders retain their own gestures; this
                        // sibling catches only the gaps between controls.
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {}
                            .accessibilityHidden(true)
                    }
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.size.height
                    } action: { height in
                        controlsHeight = height
                    }
                    .offset(y: controlsVisible || reduceMotion ? 0 : controlsHeight + 12)
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)
                    .accessibilityHidden(!controlsVisible)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(
                reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.35),
                value: controlsVisible
            )
    }
}
#endif
