#if os(iOS)
import SwiftUI

struct IOSNowPlayingView: View {
    let contentInsets: EdgeInsets
    var artworkReturnFrame: CGRect? = nil
    var playPauseReturnFrame: CGRect? = nil
    var nextReturnFrame: CGRect? = nil
    var showsDismissalPlaybackControls = false
    var isDismissing = false
    let onNavigate: (Route) -> Void
    let onClose: () -> Void
    let onDismissDragChanged: (CGSize) -> Void
    let onDismissDragEnded: (CGSize) -> Void
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.musicArtworkNamespace) private var artworkNamespace
    @Environment(\.miniPlayerArtworkSourceID) private var artworkSourceID
    @Environment(\.miniPlayerPlayPauseSourceID) private var playPauseSourceID
    @Environment(\.miniPlayerNextSourceID) private var nextSourceID
    @State private var chrome = IOSPlaybackChromeState()
    @Namespace private var headerNamespace

    private var panel: PlayerInspector? { player.nowPlayingPanel }
    private var panelAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.16)
    }
    private var canAutoHide: Bool {
        panel == .lyrics && player.isPlaying && !player.isResolving
            && player.playbackError == nil && player.lyricsDocument != nil
            && scenePhase == .active && !voiceOverEnabled
            && !dynamicTypeSize.isAccessibilitySize
    }

    var body: some View {
        ZStack {
            ArtworkKeyLightBackdrop(
                artworkReference: player.currentTrack?.coverURL,
                fallbackSeed: player.currentTrack?.coverSeed ?? "miulu"
            )
            .opacity(isDismissing ? 0 : 1)
            playerContent
                .padding(contentInsets)
        }
        .contentShape(Rectangle())
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .musicPlaylistAdditionFeedback(bottomInset: contentInsets.bottom + 90)
        .onChange(of: canAutoHide, initial: true) { _, enabled in
            chrome.setAutoHideEnabled(enabled)
        }
        .onChange(of: panel) { _, _ in chrome.wake() }
        .onChange(of: player.currentTrack?.localID) { _, _ in chrome.wake() }
        .onDisappear { chrome.stop() }
        .accessibilityAction(named: "显示播放控制") { chrome.wake() }
        .accessibilityAction(.escape, close)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var playerContent: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                dismissHandle
                if geometry.size.width > geometry.size.height, !dynamicTypeSize.isAccessibilitySize {
                    landscape
                } else {
                    portrait(availableHeight: geometry.size.height)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(isDismissing ? 0 : 1)
            .onChange(of: geometry.size) { _, _ in chrome.wake() }
        }
        .contentShape(Rectangle())
        .overlayPreferenceValue(IOSPlayerArtworkAnchorKey.self) { anchors in
            GeometryReader { geometry in
                let compact = panel != nil && !usesLandscapeLayout(in: geometry.size)
                let frame = anchors[compact ? .header : .full].map { geometry[$0] } ?? .zero
                let origin = geometry.frame(in: .global).origin
                let destination = artworkReturnFrame?.offsetBy(dx: -origin.x, dy: -origin.y) ?? frame
                // One image remains mounted as the layout switches between
                // cover and queue/lyrics. Only its destination geometry changes.
                ZStack {
                    if let artworkNamespace, let artworkSourceID {
                        // Both endpoints live in the modal's coordinate space:
                        // matched geometry cannot cross fullScreenCover hosts.
                        Color.clear
                            .frame(width: destination.width, height: destination.height)
                            .matchedGeometryEffect(id: artworkSourceID, in: artworkNamespace)
                            .position(x: destination.midX, y: destination.midY)
                        playerArtwork(compact: compact)
                            .matchedGeometryEffect(id: artworkSourceID, in: artworkNamespace, isSource: false)
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                    } else {
                        playerArtwork(compact: compact)
                            .frame(width: destination.width, height: destination.height)
                            .position(x: destination.midX, y: destination.midY)
                    }
                }
                    .opacity(isDismissing && reduceMotion ? 0 : 1)
                    // Animate panel changes only. Anchor coordinates can update
                    // during a page drag and must not lag behind the finger.
                    .animation(panelAnimation, value: panel)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlayPreferenceValue(IOSPlayerDismissalControlAnchorKey.self) { anchors in
            GeometryReader { geometry in
                let origin = geometry.frame(in: .global).origin
                ZStack {
                    if let anchor = anchors[.playPause] {
                        let frame = geometry[anchor]
                        IOSPlayerDismissalControl(
                            frame: frame,
                            destination: playPauseReturnFrame?.offsetBy(dx: -origin.x, dy: -origin.y) ?? frame,
                            namespace: artworkNamespace, sourceID: playPauseSourceID,
                            isVisible: showsDismissalPlaybackControls && playPauseReturnFrame != nil
                        ) { dismissalPlaybackButton }
                    }
                    if let anchor = anchors[.next] {
                        let frame = geometry[anchor]
                        IOSPlayerDismissalControl(
                            frame: frame,
                            destination: nextReturnFrame?.offsetBy(dx: -origin.x, dy: -origin.y) ?? frame,
                            namespace: artworkNamespace, sourceID: nextSourceID,
                            isVisible: showsDismissalPlaybackControls && nextReturnFrame != nil
                        ) { dismissalNextButton }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var dismissHandle: some View {
        Button(action: close) {
            Capsule()
                .fill(.white.opacity(0.4))
                .frame(width: 48, height: 5)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("收起播放器")
        .accessibilityHint("也可以向下拖动收起")
        .accessibilityIdentifier("nowPlayingDismissHandle")
        .overlay(alignment: .trailing) {
            // Keep both anchors mounted without drawing controls. Release can
            // start their return immediately, without another layout/appearance pass.
            HStack(spacing: 12) {
                Color.clear
                    .frame(width: 44, height: 44)
                    .anchorPreference(key: IOSPlayerDismissalControlAnchorKey.self, value: .bounds) { [.playPause: $0] }
                Color.clear
                    .frame(width: 44, height: 44)
                    .anchorPreference(key: IOSPlayerDismissalControlAnchorKey.self, value: .bounds) { [.next: $0] }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { value in
                    chrome.setInteracting(.touch, active: true, revealsControls: false)
                    onDismissDragChanged(value.translation)
                }
                .onEnded { value in
                    chrome.setInteracting(.touch, active: false, revealsControls: false)
                    onDismissDragEnded(value.predictedEndTranslation)
                }
        )
    }

    private var dismissalPlaybackButton: some View {
        Button(action: player.toggle) {
            Group {
                if player.isResolving {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .playbackControlTransition(symbol: player.isPlaying ? "pause.fill" : "play.fill")
                }
            }
            .frame(width: 44, height: 44)
        }
        .buttonStyle(PlaybackControlButtonStyle())
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
    }

    private var dismissalNextButton: some View {
        Button(action: player.next) {
            Image(systemName: "forward.fill")
                .font(.title3)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(PlaybackControlButtonStyle())
        .disabled(!player.canPlayNextTrack)
        .opacity(player.canPlayNextTrack ? 1 : 0.35)
        .accessibilityLabel("下一首")
    }

    private func usesLandscapeLayout(in size: CGSize) -> Bool {
        size.width > size.height && !dynamicTypeSize.isAccessibilitySize
    }

    @ViewBuilder
    private func portrait(availableHeight: CGFloat) -> some View {
        if panel != nil, dynamicTypeSize.isAccessibilitySize {
            ScrollView {
                VStack(spacing: 16) {
                    trackHeader(showsArtwork: true)
                    contentPanel.frame(height: max(240, availableHeight * 0.4))
                    fullControls
                }
            }
        } else if panel != nil {
            VStack(spacing: 12) {
                trackHeader(showsArtwork: true)
                if panel == .lyrics {
                    IOSLyricsPlayerPanel(controlsVisible: chrome.isVisible, onTouchChanged: lyricsTouchChanged, onSwipeDown: chrome.wake) {
                        fullControls
                    }
                } else {
                    contentPanel
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1)
                    fullControls
                }
            }
        } else {
            if dynamicTypeSize.isAccessibilitySize || availableHeight < 600 {
                ScrollView {
                    VStack(spacing: 20) {
                        artwork.frame(height: max(200, availableHeight * 0.38))
                        trackHeader(showsArtwork: false)
                        fullControls
                    }
                }
            } else {
                VStack(spacing: 20) {
                    artwork
                        .frame(minHeight: 160, maxHeight: .infinity)
                    trackHeader(showsArtwork: false)
                    fullControls
                }
            }
        }
    }

    private var landscape: some View {
        HStack(spacing: 28) {
            artwork
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 8) {
                trackHeader(showsArtwork: false)
                if panel == .lyrics {
                    IOSLyricsPlayerPanel(controlsVisible: chrome.isVisible, onTouchChanged: lyricsTouchChanged, onSwipeDown: chrome.wake) {
                        panelControls
                    }
                } else if panel != nil {
                    contentPanel
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    panelControls
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            IOSPlaybackProgressControls(onEditingChanged: editingChanged)
                            IOSPlaybackTransportControls()
                            IOSPlaybackVolumeControls(onEditingChanged: editingChanged)
                        }
                    }
                    panelControls
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var contentPanel: some View {
        switch panel {
        case .lyrics:
            SynchronizedLyricsView(presentation: .nowPlaying)
        case .queue:
            QueueInspectorView(presentation: .nowPlaying, topContentInset: 0)
        case nil:
            EmptyView()
        }
    }

    private var artwork: some View {
        GeometryReader { geometry in
            let side = max(0, min(geometry.size.width, geometry.size.height, 460))
            Color.clear
                .frame(width: side, height: side)
                .scaleEffect(player.isPlaying || panel != nil ? 1 : 0.9)
                .anchorPreference(key: IOSPlayerArtworkAnchorKey.self, value: .bounds) { [.full: $0] }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }

    private func trackHeader(showsArtwork: Bool) -> some View {
        HStack(spacing: 14) {
            if showsArtwork {
                Button {
                    chrome.wake()
                    withAnimation(panelAnimation) {
                        player.nowPlayingPanel = nil
                    }
                } label: {
                    Color.clear
                        .frame(width: 64, height: 64)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(panel != .lyrics)
                .anchorPreference(key: IOSPlayerArtworkAnchorKey.self, value: .bounds) { [.header: $0] }
                .accessibilityLabel("显示专辑封面")
                .accessibilityHint("关闭歌词并展开专辑封面")
                .accessibilityIdentifier("nowPlayingArtwork")
                .accessibilityHidden(panel != .lyrics)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(MusicDisplayText.simplified(player.currentTrack?.name ?? "未在播放"))
                    .lineLimit(2)
                    .font(showsArtwork || panel != nil ? .headline : .title2.bold())
                    .matchedGeometryEffect(id: "title", in: headerNamespace, properties: .position, anchor: .leading)
                Text(MusicDisplayText.simplified(player.currentTrack?.artistName ?? "选择一首歌曲开始聆听"))
                    .font(.body)
                    .matchedGeometryEffect(id: "subtitle", in: headerNamespace, properties: .position, anchor: .leading)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(player.currentTrack != nil)
            .overlay {
                if let track = player.currentTrack {
                    IOSPlayerTrackNavigationMenu(track: track, onNavigate: onNavigate, onPresentationChange: menuChanged)
                }
            }
            if let track = player.currentTrack {
                HStack(spacing: 2) {
                    TrackFavoriteButton(track: track)
                        .matchedGeometryEffect(id: "favorite", in: headerNamespace, properties: .position)
                    CurrentTrackActionsMenu(track: track, onNavigate: onNavigate, onPresentationChange: menuChanged)
                        .matchedGeometryEffect(id: "actions", in: headerNamespace, properties: .position)
                }
            }
        }
    }

    private func playerArtwork(compact: Bool) -> some View {
        ArtworkView(seed: player.currentTrack?.coverSeed ?? "miulu",
                    url: player.currentTrack?.coverURL, cornerRadius: isDismissing ? 6 : 12,
                    showsNote: player.currentTrack == nil, targetSize: 460)
            .shadow(color: .black.opacity(compact || isDismissing ? 0 : 0.25),
                    radius: compact || isDismissing ? 0 : 18,
                    y: compact || isDismissing ? 0 : 10)
    }

    private var fullControls: some View {
        VStack(spacing: 12) {
            IOSPlaybackProgressControls(onEditingChanged: editingChanged)
            IOSPlaybackTransportControls()
            IOSPlaybackVolumeControls(onEditingChanged: editingChanged)
            panelControls
        }
    }

    private var panelControls: some View {
        HStack(spacing: 0) {
            panelButton(.lyrics, title: "歌词", symbol: "quote.bubble")
            AirPlayRoutePicker { presented in
                chrome.setInteracting(.routePicker, active: presented)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .accessibilityLabel("音频输出与 AirPlay")
            panelButton(.queue, title: "播放队列", symbol: "list.bullet")
        }
    }

    private func panelButton(_ selection: PlayerInspector, title: String, symbol: String) -> some View {
        Button {
            chrome.wake()
            withAnimation(panelAnimation) {
                if selection == .lyrics { player.toggleNowPlayingLyrics() }
                else { player.toggleNowPlayingQueue() }
            }
        } label: {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 44, height: 44)
                .background(panel == selection ? .white.opacity(0.18) : .clear, in: .circle)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selection == .lyrics && !player.canShowNowPlayingLyrics)
        .opacity(selection == .lyrics && !player.canShowNowPlayingLyrics ? 0.3 : 1)
        .accessibilityLabel(panel == selection ? (selection == .queue ? "隐藏播放队列" : "显示专辑封面") : "显示\(title)")
        .accessibilityValue(selection == .lyrics && !player.canShowNowPlayingLyrics
            ? "暂无可用歌词" : panel == selection ? "已选择" : "未选择")
    }

    private func editingChanged(_ editing: Bool) {
        chrome.setInteracting(.scrubbing, active: editing)
    }

    private func menuChanged(_ presented: Bool) {
        chrome.setInteracting(.menu, active: presented, revealsControls: false)
    }

    private func lyricsTouchChanged(_ touching: Bool) {
        chrome.setInteracting(.touch, active: touching, revealsControls: false)
    }

    private func close() {
        chrome.stop()
        onClose()
    }
}

private enum IOSPlayerArtworkPlacement: Hashable {
    case full
    case header
}

private struct IOSPlayerArtworkAnchorKey: PreferenceKey {
    static var defaultValue: [IOSPlayerArtworkPlacement: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [IOSPlayerArtworkPlacement: Anchor<CGRect>],
                       nextValue: () -> [IOSPlayerArtworkPlacement: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

private enum IOSPlayerDismissalControlPlacement: Hashable {
    case playPause
    case next
}

private struct IOSPlayerDismissalControlAnchorKey: PreferenceKey {
    static var defaultValue: [IOSPlayerDismissalControlPlacement: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [IOSPlayerDismissalControlPlacement: Anchor<CGRect>],
                       nextValue: () -> [IOSPlayerDismissalControlPlacement: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

private struct IOSPlayerDismissalControl<Label: View>: View {
    let frame: CGRect
    let destination: CGRect
    let namespace: Namespace.ID?
    let sourceID: UUID?
    let isVisible: Bool
    @ViewBuilder let label: Label

    var body: some View {
        ZStack {
            if let namespace, let sourceID {
                // Mirror the accessory inside the modal: matched geometry
                // cannot directly connect different fullScreenCover hosts.
                Color.clear
                    .frame(width: destination.width, height: destination.height)
                    .matchedGeometryEffect(id: sourceID, in: namespace)
                    .position(x: destination.midX, y: destination.midY)
                label
                    .matchedGeometryEffect(id: sourceID, in: namespace, isSource: false)
                    .position(x: frame.midX, y: frame.midY)
            } else {
                label.position(x: destination.midX, y: destination.midY)
            }
        }
        .opacity(isVisible ? 1 : 0)
    }
}
#endif
