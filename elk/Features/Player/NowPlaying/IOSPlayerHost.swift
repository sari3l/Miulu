#if os(iOS)
import SwiftUI

struct IOSPlayerHost<Content: View>: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var artworkNamespace
    @State private var miniPlayerSourceID = UUID()
    @State private var pendingRoute: Route?
    @State private var dragOffset: CGFloat = 0
    @State private var isSettling = false
    let onNavigate: (Route) -> Void
    @ViewBuilder let content: Content

    var body: some View {
        content
            .accessibilityHidden(player.showNowPlaying)
            .background {
                // Keep the source layer attached for the entire app session,
                // including after the user dismisses the full-screen player.
                ZStack(alignment: .bottomTrailing) {
                    Color(uiColor: .systemBackground)
                    // AVKit animates back to this layer when PiP stops. Keep
                    // its target tiny and stable, outside the lyric viewport.
                    // The video buffer supplies the floating window's ratio.
                    LyricsPictureInPictureSource(controller: player.floatingLyrics)
                        .frame(width: 1, height: 1)
                        .clipped()
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transaction { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .fullScreenCover(isPresented: Bindable(player).showNowPlaying, onDismiss: didDismiss) {
                GeometryReader { safeGeometry in
                    // Capture the modal's own insets, then size the stationary
                    // player canvas to the screen exactly once. Move the canvas,
                    // not its safe-area reader, so dragging cannot reflow lyrics.
                    GeometryReader { fullGeometry in
                        IOSNowPlayingView(
                            contentInsets: safeGeometry.safeAreaInsets,
                            onNavigate: { route in
                                pendingRoute = route
                                settle(dismiss: true, height: fullGeometry.size.height)
                            },
                            onClose: { settle(dismiss: true, height: fullGeometry.size.height) },
                            onDismissDragChanged: dragChanged,
                            onDismissDragEnded: { projected in
                                settle(dismiss: IOSPlayerDismissalPolicy.shouldDismiss(
                                    offset: dragOffset, predictedOffset: projected.height,
                                    height: fullGeometry.size.height
                                ), height: fullGeometry.size.height)
                            }
                        )
                        .frame(width: fullGeometry.size.width, height: fullGeometry.size.height)
                        .clipShape(.rect(cornerRadius: min(dragOffset, 24)))
                        .offset(y: dragOffset)
                        .allowsHitTesting(!isSettling)
                    }
                    .ignoresSafeArea(.container)
                }
                .presentationBackground(.clear)
                .interactiveDismissDisabled()
                .preferredColorScheme(.dark)
                .environment(\.musicArtworkNamespace, artworkNamespace)
            }
            .background {
                IOSOrientationPolicy(allowsLandscape: player.showNowPlaying)
                    .allowsHitTesting(false)
            }
            .environment(\.musicArtworkNamespace, artworkNamespace)
            .environment(\.miniPlayerArtworkSourceID, miniPlayerSourceID)
    }

    private func didDismiss() {
        dragOffset = 0
        isSettling = false
        guard let route = pendingRoute else { return }
        pendingRoute = nil
        onNavigate(route)
    }

    private func dragChanged(_ translation: CGSize) {
        guard !isSettling else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            dragOffset = max(0, translation.height)
        }
    }

    private func settle(dismiss: Bool, height: CGFloat) {
        guard !isSettling else { return }
        isSettling = true
        withAnimation(reduceMotion ? .linear(duration: 0.15) : .spring(duration: 0.32, bounce: 0)) {
            dragOffset = dismiss ? height : 0
        } completion: {
            if dismiss {
                // The page has already moved offscreen; don't run a second
                // modal dismissal animation or reset its offset before removal.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { player.dismissNowPlaying() }
            } else {
                isSettling = false
            }
        }
    }
}
#endif
