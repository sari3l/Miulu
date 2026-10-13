#if os(iOS)
import SwiftUI

struct IOSPlayerHost<Content: View>: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var artworkNamespace
    @State private var miniPlayerSourceID = UUID()
    @State private var miniPlayerPlayPauseSourceID = UUID()
    @State private var miniPlayerNextSourceID = UUID()
    @State private var pendingRoute: Route?
    @State private var dragOffset: CGFloat = 0
    @State private var isSettling = false
    @State private var isCollapsing = false
    @State private var miniPlayerArtworkFrame: CGRect = .zero
    @State private var miniPlayerPlayPauseFrame: CGRect = .zero
    @State private var miniPlayerNextFrame: CGRect = .zero
    @State private var showsDismissalPlaybackControls = false
    let onNavigate: (Route) -> Void
    @ViewBuilder let content: Content

    var body: some View {
        content
            .accessibilityHidden(player.showNowPlaying)
            .onPreferenceChange(IOSMiniPlayerArtworkFrameKey.self) { frame in
                if frame.width > 0, frame.height > 0 {
                    miniPlayerArtworkFrame = frame
                }
            }
            .onPreferenceChange(IOSMiniPlayerPlayPauseFrameKey.self) { frame in
                if frame.width > 0, frame.height > 0 {
                    miniPlayerPlayPauseFrame = frame
                }
            }
            .onPreferenceChange(IOSMiniPlayerNextFrameKey.self) { frame in
                // Inline accessories omit next; don't retain its old destination.
                miniPlayerNextFrame = frame
            }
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
                            artworkReturnFrame: isCollapsing && !reduceMotion ? miniPlayerArtworkFrame : nil,
                            playPauseReturnFrame: showsDismissalPlaybackControls ? miniPlayerPlayPauseFrame : nil,
                            nextReturnFrame: showsDismissalPlaybackControls && !miniPlayerNextFrame.isEmpty ? miniPlayerNextFrame : nil,
                            showsDismissalPlaybackControls: showsDismissalPlaybackControls,
                            isDismissing: isCollapsing,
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
                                ), height: fullGeometry.size.height, fromDrag: true)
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
                .environment(\.miniPlayerArtworkSourceID, miniPlayerSourceID)
                .environment(\.miniPlayerPlayPauseSourceID, miniPlayerPlayPauseSourceID)
                .environment(\.miniPlayerNextSourceID, miniPlayerNextSourceID)
            }
            .background {
                IOSOrientationPolicy(allowsLandscape: player.showNowPlaying)
                    .allowsHitTesting(false)
            }
            .environment(\.musicArtworkNamespace, artworkNamespace)
            .environment(\.miniPlayerArtworkSourceID, miniPlayerSourceID)
            .environment(\.miniPlayerPlayPauseSourceID, miniPlayerPlayPauseSourceID)
            .environment(\.miniPlayerNextSourceID, miniPlayerNextSourceID)
            .task(id: player.currentTrack?.coverURL) {
                // Prepare the song's colors while the mini player is visible,
                // instead of starting artwork analysis when the modal opens.
                guard let reference = player.currentTrack?.coverURL else { return }
                _ = await ArtworkBackdropPaletteProvider.shared.palette(for: reference)
            }
    }

    private func didDismiss() {
        dragOffset = 0
        isSettling = false
        isCollapsing = false
        showsDismissalPlaybackControls = false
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

    private func settle(dismiss: Bool, height: CGFloat, fromDrag: Bool = false) {
        guard !isSettling else { return }
        isSettling = true
        withAnimation(
            reduceMotion ? .easeOut(duration: 0.15)
                : dismiss ? .easeOut(duration: 0.16) : .spring(duration: 0.32, bounce: 0),
            completionCriteria: .removed
        ) {
            if dismiss, player.currentTrack != nil,
               miniPlayerArtworkFrame.width > 0, miniPlayerArtworkFrame.height > 0 {
                // Keep the dragged canvas where it is while its artwork
                // travels back to the mini player. The other content fades.
                // Toolbar controls are already laid out and hidden. Reveal
                // and move them in this same transaction, without a ready callback.
                showsDismissalPlaybackControls = fromDrag && !reduceMotion && !miniPlayerPlayPauseFrame.isEmpty
                isCollapsing = true
            } else {
                dragOffset = dismiss ? height : 0
            }
        } completion: {
            if dismiss {
                // The shared artwork has reached the mini player (or the
                // fallback page is offscreen); avoid a second modal animation.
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
