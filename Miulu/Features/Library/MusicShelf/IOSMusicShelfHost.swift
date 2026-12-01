#if os(iOS)
import SwiftUI

/// Rotation changes the browsing surface without replacing its navigation state.
struct IOSMusicShelfHost<Content: View>: View {
    @State private var isLandscape = false
    @State private var kind = MusicShelfKind.albums
    @State private var selections: [MusicShelfKind: String] = [:]
    @ViewBuilder let content: Content

    var body: some View {
        content
            .opacity(isLandscape ? 0 : 1)
            .disabled(isLandscape)
            .accessibilityHidden(isLandscape)
            .overlay {
                if isLandscape {
                    MusicShelfView(kind: $kind, selections: $selections)
                        .ignoresSafeArea(.keyboard)
                }
            }
            .background {
                // Measure the whole container, independently of keyboard and
                // tab-bar insets. Typing in portrait must not open the shelf.
                GeometryReader { geometry in
                    Color.clear
                        .onChange(of: geometry.size.width > geometry.size.height, initial: true) { _, landscape in
                            isLandscape = landscape
                        }
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
    }
}
#endif
