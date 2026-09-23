#if os(iOS)
import SwiftUI

struct IOSPlayerHost<Content: View>: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0
    @State private var isSettling = false
    let onNavigate: (Route) -> Void
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geometry in
            content
                .accessibilityHidden(player.showNowPlaying)
                .allowsHitTesting(!player.showNowPlaying)
                .overlay {
                    if player.showNowPlaying {
                        // Expand a stationary container into the safe areas. Expanding
                        // the moving view itself changes its proposed height as it
                        // crosses those areas, which repositions the lyric scroll anchor.
                        GeometryReader { playerGeometry in
                            IOSNowPlayingView(
                                contentInsets: geometry.safeAreaInsets,
                                onNavigate: { route in
                                    player.dismissNowPlaying()
                                    onNavigate(route)
                                },
                                onDismissDragChanged: { translation in
                                    guard !isSettling else { return }
                                    var transaction = Transaction()
                                    transaction.disablesAnimations = true
                                    withTransaction(transaction) {
                                        dragOffset = IOSPlayerDismissalPolicy.offset(
                                            vertical: translation.height
                                        )
                                    }
                                },
                                onDismissDragEnded: { predicted in
                                    settleDrag(predictedOffset: predicted.height, height: playerGeometry.size.height)
                                }
                            )
                            .frame(width: playerGeometry.size.width, height: playerGeometry.size.height)
                            .offset(y: dragOffset)
                            .allowsHitTesting(!isSettling)
                        }
                        .ignoresSafeArea(.container)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    }
                }
        }
        .background {
            IOSOrientationPolicy(allowsLandscape: player.showNowPlaying)
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.38), value: player.showNowPlaying)
        .onChange(of: player.showNowPlaying) { _, _ in dragOffset = 0 }
    }

    private func settleDrag(predictedOffset: CGFloat, height: CGFloat) {
        guard !isSettling else { return }
        let dismiss = IOSPlayerDismissalPolicy.shouldDismiss(offset: dragOffset, predictedOffset: predictedOffset, height: height)
        isSettling = true
        withAnimation(reduceMotion ? .linear(duration: 0.15) : .spring(duration: 0.3, bounce: 0)) {
            dragOffset = dismiss ? height + 100 : 0
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if dismiss { player.dismissNowPlaying() }
                dragOffset = 0
                isSettling = false
            }
        }
    }
}
#endif
