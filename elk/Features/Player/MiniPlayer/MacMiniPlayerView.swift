import SwiftUI
import SwiftData

struct MacMiniPlayerView: View {
    private static let horizontalMargin: CGFloat = 30
    private static let buttonSpacing: CGFloat = 5
    private static let leftControlWidth: CGFloat = 132
    private static let mimumWidth: CGFloat = 450
    private static let maximumWidth: CGFloat = 700

    @Environment(PlayerController.self) private var player
    @Environment(\.appTheme) private var appTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVolumeExpanded = false

    var body: some View {
        @Bindable var player = player
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: Self.buttonSpacing) {
                    iconButton("shuffle", active: player.isShuffled) {
                        player.isShuffled.toggle()
                    }
                    .accessibilityLabel("随机播放")
                    .accessibilityValue(player.isShuffled ? "已开启" : "已关闭")
                    iconButton("backward.fill") { player.previous() }
                    Button(action: player.toggle) {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .frame(width: 32, height: 32)
                            .playbackControlTransition(symbol: player.isPlaying ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(PlaybackControlButtonStyle())
                    .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
                    .disabled(player.currentTrack == nil)
                    iconButton("forward.fill") { player.next() }
                    iconButton(repeatSymbol, active: player.repeatMode != .off) {
                        player.cycleRepeat()
                    }
                    .accessibilityLabel("循环模式")
                    .accessibilityValue(repeatDescription)
                }
                .frame(width: Self.leftControlWidth)
                .opacity(player.currentTrack == nil ? 0.38 : 1)
                .disabled(player.currentTrack == nil)

                centerStage
                    .layoutPriority(1)

                HStack(spacing: Self.buttonSpacing) {
                    ZStack(alignment: .trailing) {
                        if isVolumeExpanded {
                            Slider(value: $player.volume, in: 0...1)
                                .frame(width: 78)
                                .controlSize(.small)
                                .accessibilityLabel("音量")
                                .disabled(!player.supportsAppVolume)
                                .help(player.supportsAppVolume ? "调整音量" : "Apple Music 请使用系统音量")
                                .transition(
                                    .move(edge: .trailing)
                                        .combined(with: .opacity)
                                )
                        } else {
                            HStack(spacing: Self.buttonSpacing) {
                                iconButton(
                                    "quote.bubble",
                                    active: player.isInspectorPresented && player.inspector == .lyrics
                                ) {
                                    withAnimation(reduceMotion ? nil : PlaybackControlMotion.panel) {
                                        player.toggleLyrics()
                                    }
                                }
                                .accessibilityLabel("歌词")
                                .accessibilityValue(player.isInspectorPresented && player.inspector == .lyrics ? "已显示" : "已隐藏")
                                iconButton(
                                    "list.bullet",
                                    active: player.isInspectorPresented && player.inspector == .queue
                                ) {
                                    withAnimation(reduceMotion ? nil : PlaybackControlMotion.panel) {
                                        player.toggleQueue()
                                    }
                                }
                                .accessibilityLabel("播放队列")
                                .accessibilityValue(player.isInspectorPresented && player.inspector == .queue ? "已显示" : "已隐藏")
#if os(macOS)
                                AirPlayRoutePicker(
                                    player: player.routePlayer,
                                    activeColor: NSColor(appTheme.tint)
                                )
                                    .frame(width: 28, height: 28)
                                    .accessibilityLabel("隔空播放")
                                    .disabled(player.activeEngineKind == .appleMusic)
                                    .help(player.activeEngineKind == .appleMusic ? "Apple Music 请使用系统音频输出设置" : "选择隔空播放设备")
#endif
                            }
                            .transition(.opacity)
                        }
                    }
                    .frame(width: 78, height: 28, alignment: .trailing)
                    .clipped()

                    Button {
                        isVolumeExpanded.toggle()
                    } label: {
                        Image(systemName: volumeSymbol)
                            .foregroundStyle(.primary)
                            .frame(width: 20, height: 28)
                            .contentShape(Rectangle())
                            .playbackControlTransition(symbol: volumeSymbol)
                    }
                    .buttonStyle(PlaybackControlButtonStyle())
                    .accessibilityLabel(isVolumeExpanded ? "收起音量控制" : "展开音量控制")
                    .accessibilityValue("\(Int((player.volume * 100).rounded()))%")
                    .help(isVolumeExpanded ? "收起音量控制" : "调整音量")
                }
                .frame(width: 103, alignment: .trailing)
                .animation(
                    reduceMotion ? nil : PlaybackControlMotion.panel,
                    value: isVolumeExpanded
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .elkGlass()
            .contentShape(.interaction, Capsule())
            .padding(.horizontal, Self.horizontalMargin)
            Color.clear.frame(height: 4).allowsHitTesting(false)
        }
        .frame(minWidth: Self.mimumWidth, maxWidth: Self.maximumWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var centerStage: some View {
        if let track = player.currentTrack {
            MacMiniPlayerTrackStage(track: track)
        } else {
            Image("ELKSymbolVector")
                .resizable()
                .scaledToFit()
                .frame(width: 44, height: 32)
                .foregroundStyle(.secondary.opacity(0.85))
                .frame(maxWidth: .infinity, minHeight: 48)
                .accessibilityLabel("Miulu，未在播放")
        }
    }

    private var repeatSymbol: String {
        player.repeatMode == .one ? "repeat.1" : "repeat"
    }

    private var repeatDescription: String {
        switch player.repeatMode {
        case .off: "已关闭"
        case .all: "列表循环"
        case .one: "单曲循环"
        }
    }

    private var volumeSymbol: String {
        if player.volume <= 0.001 { return "speaker.slash.fill" }
        if player.volume < 0.34 { return "speaker.wave.1.fill" }
        if player.volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func iconButton(_ systemName: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .foregroundStyle(active ? appTheme.accentForeground : Color.primary)
                .frame(width: 20, height: 28)
                .contentShape(Rectangle())
                .playbackControlTransition(symbol: systemName, isActive: active)
        }
        .buttonStyle(PlaybackControlButtonStyle())
    }
}

private enum MacMiniPlayerTrackMetrics {
    static let detailsHeight: CGFloat = 38
    static let stageHeight: CGFloat = 48
    static let progressHoverTargetHeight: CGFloat = 16
    static let collapsedProgressHitTargetHeight: CGFloat = 6
}

private struct MacMiniPlayerTrackStage: View {
    private static let secondaryActionsMinimumWidth: CGFloat = 260
    private static let progressHoverExpansionDelay: Duration = .milliseconds(500)

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appTheme) private var appTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @State private var isProgressHovering = false
    @State private var isArtworkHovering = false
    @State private var isProgressExpanded = false
    @State private var progressPreviewTime: TimeInterval?
    @State private var favoriteErrorMessage = ""
    @State private var isShowingFavoriteError = false

    let track: Track

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                trackDetailsView(
                    showsSecondaryActions:
                        geometry.size.width >= Self.secondaryActionsMinimumWidth
                )
                .blur(radius: isProgressExpanded ? 3.5 : 0)
                .opacity(isProgressExpanded ? 0.16 : 1)
                .allowsHitTesting(!isProgressExpanded)
                .accessibilityHidden(isProgressExpanded)

                MacMiniPlayerProgressTimingView(previewTime: $progressPreviewTime)
                    .opacity(isProgressExpanded ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .frame(height: MacMiniPlayerTrackMetrics.detailsHeight)
            .frame(maxWidth: .infinity)
            .frame(maxHeight: .infinity, alignment: .center)
            .overlay(alignment: .bottom) {
                MacPlaybackProgressView(
                    isExpanded: $isProgressExpanded,
                    previewTime: $progressPreviewTime
                )
            }
        }
        .frame(height: MacMiniPlayerTrackMetrics.stageHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                isHovering = true
                isProgressHovering = location.y >= (
                    MacMiniPlayerTrackMetrics.stageHeight
                        - MacMiniPlayerTrackMetrics.progressHoverTargetHeight
                )
            case .ended:
                isHovering = false
                isProgressHovering = false
                guard isProgressExpanded else { return }
                isProgressExpanded = false
                progressPreviewTime = nil
            }
        }
        .task(id: isProgressHovering) {
            guard isProgressHovering, !isProgressExpanded else { return }
            try? await Task.sleep(for: Self.progressHoverExpansionDelay)
            guard !Task.isCancelled, isProgressHovering, !isProgressExpanded else {
                return
            }
            isProgressExpanded = true
        }
        .animation(
            reduceMotion ? nil : PlaybackControlMotion.stateChange,
            value: isFavoriteToggleVisible
        )
        .animation(
            reduceMotion ? nil : PlaybackControlMotion.stateChange,
            value: isProgressExpanded
        )
        .alert("操作失败", isPresented: $isShowingFavoriteError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(favoriteErrorMessage)
        }
    }

    private func trackDetailsView(showsSecondaryActions: Bool) -> some View {
        HStack(alignment: .center, spacing: 9) {
            Button(action: player.presentNowPlaying) {
                ZStack {
                    ArtworkView(
                        seed: track.coverSeed,
                        url: track.coverURL,
                        cornerRadius: 6,
                        showsNote: false,
                        targetSize: 38
                    )
                    .scaleEffect(isArtworkHovering && !reduceMotion ? 1.06 : 1)
                    .brightness(isArtworkHovering ? -0.14 : 0)

                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.75), radius: 2, y: 1)
                        .opacity(isArtworkHovering ? 1 : 0)
                        .scaleEffect(isArtworkHovering || reduceMotion ? 1 : 0.86)
                        .accessibilityHidden(true)
                }
                .frame(width: 38, height: 38)
                .clipShape(.rect(cornerRadius: 6))
                .contentShape(.rect(cornerRadius: 6))
                .onHover { hovering in
                    isArtworkHovering = hovering
                }
                .animation(reduceMotion ? nil : PlaybackControlMotion.stateChange, value: isArtworkHovering)
            }
            .buttonStyle(PlaybackControlButtonStyle())
            .accessibilityLabel("打开\(track.name)的播放页")
            .help("打开播放页")

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(MusicDisplayText.simplified(track.name))
                        .font(.headline)
                        .lineLimit(1)

                    Button(action: toggleFavorite) {
                        Image(systemName: track.isFavorite ? "star.fill" : "star")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(
                                track.isFavorite ? appTheme.accentForeground : Color.secondary
                            )
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                            .playbackControlTransition(
                                symbol: track.isFavorite ? "star.fill" : "star",
                                isActive: track.isFavorite
                            )
                    }
                    .buttonStyle(PlaybackControlButtonStyle())
                    .opacity(isFavoriteToggleVisible ? 1 : 0)
                    .allowsHitTesting(isFavoriteToggleVisible)
                    .accessibilityHidden(!isFavoriteToggleVisible)
                    .accessibilityLabel(track.isFavorite ? "取消喜欢\(track.name)" : "喜欢\(track.name)")
                    .help(track.isFavorite ? "取消喜欢" : "喜欢")
                }
                Text(MusicDisplayText.simplified(subtitle))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

#if os(macOS)
            if showsSecondaryActions {
                PlaybackQualityMenu()
                CurrentTrackActionsMenu(track: track)
            }
#endif
        }
    }

    private var isFavoriteToggleVisible: Bool {
        track.isFavorite || isHovering
    }

    private var subtitle: String {
        guard !track.albumName.isEmpty else { return track.artistName }
        return "\(track.artistName) — \(track.albumName)"
    }

    private func toggleFavorite() {
        Task { @MainActor in
            do {
                try await library.toggleFavorite(track, in: modelContext)
            } catch is CancellationError {
                return
            } catch {
                favoriteErrorMessage = error.localizedDescription
                isShowingFavoriteError = true
            }
        }
    }
}

private struct MacMiniPlayerProgressTimingView: View {
    @Environment(PlayerController.self) private var player
    @Binding var previewTime: TimeInterval?

    private var displayedTime: TimeInterval {
        previewTime ?? player.currentTime
    }

    private var remainingTime: TimeInterval {
        max(player.duration - displayedTime, 0)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(displayedTime.mmss)
            Spacer(minLength: 0)
            Text("−\(remainingTime.mmss)")
        }
        .font(.callout.weight(.semibold).monospacedDigit())
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}

private struct MacPlaybackProgressView: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isExpanded: Bool
    @Binding var previewTime: TimeInterval?

    private var displayedTime: TimeInterval {
        previewTime ?? player.currentTime
    }

    private var remainingTime: TimeInterval {
        max(player.duration - displayedTime, 0)
    }

    private var progress: Double {
        guard player.duration > 0 else { return 0 }
        return min(max(displayedTime / player.duration, 0), 1)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(isExpanded ? 0.24 : 0.12))
                Capsule()
                    .fill(Color.primary.opacity(isExpanded ? 0.95 : 0.72))
                    .frame(width: geometry.size.width * progress)
            }
            .frame(height: isExpanded ? 8 : 3)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .offset(y: isExpanded ? -2 : 0)
            .contentShape(Rectangle())
            .gesture(seekGesture(width: geometry.size.width))
        }
        .frame(
            height: isExpanded
                ? MacMiniPlayerTrackMetrics.progressHoverTargetHeight
                : MacMiniPlayerTrackMetrics.collapsedProgressHitTargetHeight
        )
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : PlaybackControlMotion.stateChange, value: isExpanded)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(displayedTime.mmss)，剩余\(remainingTime.mmss)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                player.seek(displayedTime + 10)
            case .decrement:
                player.seek(displayedTime - 10)
            @unknown default:
                break
            }
        }
    }

    private func seekGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard width > 0, player.duration > 0 else { return }
                let fraction = min(max(value.location.x / width, 0), 1)
                previewTime = player.duration * fraction
            }
            .onEnded { value in
                guard width > 0, player.duration > 0 else {
                    previewTime = nil
                    return
                }
                let fraction = min(max(value.location.x / width, 0), 1)
                player.seek(player.duration * fraction)
                previewTime = nil
            }
    }
}
