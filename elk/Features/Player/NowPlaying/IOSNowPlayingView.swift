#if os(iOS)
import SwiftUI

struct IOSNowPlayingView: View {
    let contentInsets: EdgeInsets
    let onNavigate: (Route) -> Void
    let onDismissDragChanged: (CGSize) -> Void
    let onDismissDragEnded: (CGSize) -> Void
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var chrome = IOSPlaybackChromeState()

    private var panel: PlayerInspector? { player.nowPlayingPanel }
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
                fallbackSeed: player.currentTrack?.coverSeed ?? "elk"
            )
            playerContent
                .padding(contentInsets)
        }
        .contentShape(Rectangle())
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .onChange(of: canAutoHide, initial: true) { _, enabled in
            chrome.setAutoHideEnabled(enabled)
        }
        .onChange(of: panel) { _, _ in chrome.wake() }
        .onChange(of: player.currentTrack?.localID) { _, _ in chrome.wake() }
        .onDisappear { chrome.stop() }
        .accessibilityAction(named: "显示播放控制") { chrome.wake() }
        .accessibilityAction(.escape, close)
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
            .onChange(of: geometry.size) { _, _ in chrome.wake() }
        }
        .contentShape(Rectangle())
        .clipped()
    }

    private var dismissHandle: some View {
        Button(action: close) {
            Capsule()
                .fill(.white.opacity(0.4))
                .frame(width: 48, height: 5)
                .frame(width: 76, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("收起播放器")
        .accessibilityHint("也可以向下拖动收起")
        .frame(maxWidth: .infinity)
        .highPriorityGesture(
            // The player moves during the gesture. Measuring in its local space
            // feeds that movement back into translation and makes the view jitter.
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { value in onDismissDragChanged(value.translation) }
                .onEnded { value in onDismissDragEnded(value.predictedEndTranslation) }
        )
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
            ViewThatFits(in: .vertical) {
                VStack(spacing: 20) {
                    artwork
                        .frame(minHeight: 160, maxHeight: .infinity)
                    trackHeader(showsArtwork: false)
                    fullControls
                }
                ScrollView {
                    VStack(spacing: 20) {
                        artwork.frame(height: max(200, availableHeight * 0.38))
                        trackHeader(showsArtwork: false)
                        fullControls
                    }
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
            ArtworkView(
                seed: player.currentTrack?.coverSeed ?? "elk",
                url: player.currentTrack?.coverURL,
                cornerRadius: 12,
                showsNote: player.currentTrack == nil,
                targetSize: side
            )
            .frame(width: side, height: side)
            .scaleEffect(player.isPlaying || panel != nil ? 1 : 0.9)
            .shadow(color: .black.opacity(0.25), radius: 18, y: 10)
            .animation(reduceMotion ? nil : .spring(duration: 0.4), value: player.isPlaying)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }

    private func trackHeader(showsArtwork: Bool) -> some View {
        HStack(spacing: 14) {
            if showsArtwork {
                ArtworkView(
                    seed: player.currentTrack?.coverSeed ?? "elk",
                    url: player.currentTrack?.coverURL,
                    cornerRadius: 8,
                    targetSize: 64
                )
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(MusicDisplayText.simplified(player.currentTrack?.name ?? "未在播放"))
                    .font(showsArtwork || panel != nil ? .headline : .title2.bold())
                    .lineLimit(2)
                Text(MusicDisplayText.simplified(player.currentTrack?.artistName ?? "选择一首歌曲开始聆听"))
                    .font(.body)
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
                CurrentTrackActionsMenu(track: track, onPresentationChange: menuChanged)
            }
        }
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
        HStack {
            panelButton(.lyrics, title: "歌词", symbol: "quote.bubble")
            Spacer()
            AirPlayRoutePicker { presented in
                chrome.setInteracting(.routePicker, active: presented)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("音频输出与 AirPlay")
            Spacer()
            panelButton(.queue, title: "播放队列", symbol: "list.bullet")
        }
        .padding(.horizontal, 24)
    }

    private func panelButton(_ selection: PlayerInspector, title: String, symbol: String) -> some View {
        Button {
            chrome.wake()
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                if selection == .lyrics { player.toggleNowPlayingLyrics() }
                else { player.toggleNowPlayingQueue() }
            }
        } label: {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 44, height: 44)
                .background(panel == selection ? .white.opacity(0.18) : .clear, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(panel == selection ? "显示专辑封面" : "显示\(title)")
        .accessibilityValue(panel == selection ? "已选择" : "未选择")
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
        player.dismissNowPlaying()
    }
}
#endif
