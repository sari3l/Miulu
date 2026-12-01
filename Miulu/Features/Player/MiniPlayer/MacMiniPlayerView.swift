import SwiftUI
import SwiftData

struct MacMiniPlayerView: View {
    private static let horizontalMargin: CGFloat = 24
    private static let contentPadding: CGFloat = 14
    private static let buttonSpacing: CGFloat = 6
    private static let buttonWidth: CGFloat = 28
    private static let buttonHeight: CGFloat = 36
    private static let buttonSymbolSize: CGFloat = 17
    private static let transportButtonSpacing: CGFloat = 4
    private static let transportButtonWidth: CGFloat = 24
    private static let transportSymbolSize: CGFloat = 14
    private static let playPauseButtonSize: CGFloat = 36
    private static let leftControlWidth = transportButtonWidth * 4 + playPauseButtonSize + transportButtonSpacing * 4
    private static let accessoryControlWidth = buttonWidth * 3 + buttonSpacing * 2
    private static let rightControlWidth = accessoryControlWidth + buttonWidth + buttonSpacing
    private static let minimumWidth: CGFloat = 480
    private static let maximumWidth: CGFloat = 760

    @Environment(PlayerController.self) private var player
    @Environment(\.appTheme) private var appTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var isVolumeExpanded = false

    var body: some View {
        @Bindable var player = player
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: Self.transportButtonSpacing) {
                    iconButton("shuffle", active: player.isShuffled, isTransport: true) {
                        player.isShuffled.toggle()
                    }
                    .accessibilityLabel("随机播放")
                    .accessibilityValue(player.isShuffled ? "已开启" : "已关闭")
                    iconButton("backward.fill", isTransport: true) { player.previous() }
                        .disabled(!player.canPlayPreviousTrack)
                        .opacity(player.canPlayPreviousTrack ? 1 : 0.35)
                        .accessibilityLabel("上一首")
                    Button(action: player.toggle) {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 25))
                            .frame(width: Self.playPauseButtonSize, height: Self.playPauseButtonSize)
                            .contentShape(Rectangle())
                            .playbackControlTransition(symbol: player.isPlaying ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(PlaybackControlButtonStyle())
                    .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
                    .disabled(player.currentTrack == nil)
                    iconButton("forward.fill", isTransport: true) { player.next() }
                        .disabled(!player.canPlayNextTrack)
                        .opacity(player.canPlayNextTrack ? 1 : 0.35)
                        .accessibilityLabel("下一首")
                    iconButton(repeatSymbol, active: player.repeatMode != .off, isTransport: true) {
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
                            Group {
                                if player.supportsAppVolume {
                                    Slider(value: $player.volume, in: 0...1)
                                        .controlSize(.small)
                                        .tint(colorScheme == .dark ? .white : .black)
                                        .accessibilityLabel("音量")
                                } else {
                                    Text("使用系统音量")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: Self.accessoryControlWidth)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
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
                                    normalColor: NSColor(appTheme.tint),
                                    activeColor: NSColor(appTheme.tint)
                                )
                                    .frame(width: Self.buttonWidth, height: Self.buttonHeight)
                                    .accessibilityLabel("隔空播放")
                                    .disabled(player.activeEngineKind == .appleMusic)
                                    .help(player.activeEngineKind == .appleMusic ? "Apple Music 请使用系统音频输出设置" : "选择隔空播放设备")
#endif
                            }
                            .transition(.opacity)
                        }
                    }
                    .frame(width: Self.accessoryControlWidth, height: Self.buttonHeight, alignment: .trailing)
                    .clipped()

                    Button {
                        isVolumeExpanded.toggle()
                    } label: {
                        MacMiniPlayerVolumeSymbol(
                            volume: player.supportsAppVolume ? player.volume : 1,
                            pointSize: Self.buttonSymbolSize
                        )
                            .foregroundStyle(.primary)
                            .frame(width: Self.buttonWidth, height: Self.buttonHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlaybackControlButtonStyle())
                    .accessibilityLabel(isVolumeExpanded ? "收起音量控制" : "展开音量控制")
                    .accessibilityValue(player.supportsAppVolume ? "\(Int((player.volume * 100).rounded()))%" : "使用系统音量")
                    .help(player.supportsAppVolume ? (isVolumeExpanded ? "收起音量控制" : "调整音量") : "Apple Music 请使用系统音量")
                }
                .frame(width: Self.rightControlWidth, alignment: .trailing)
                .background {
                    Capsule()
                        .fill(.primary.opacity(0.035))
                        .overlay {
                            Capsule().strokeBorder(.white.opacity(0.7), lineWidth: 1)
                        }
                        .padding(.horizontal, -6)
                        .padding(.vertical, -3)
                        .opacity(isVolumeExpanded ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .animation(
                    reduceMotion ? nil : PlaybackControlMotion.panel,
                    value: isVolumeExpanded
                )
                .onChange(of: player.supportsAppVolume) {
                    isVolumeExpanded = false
                }
            }
            .padding(.horizontal, Self.contentPadding)
            .padding(.vertical, 4)
            .glassEffect(.clear.interactive(), in: .capsule)
            .contentShape(.interaction, Capsule())
            .padding(.horizontal, Self.horizontalMargin)
            Color.clear.frame(height: 4).allowsHitTesting(false)
        }
        .frame(minWidth: Self.minimumWidth, maxWidth: Self.maximumWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var centerStage: some View {
        if let track = player.currentTrack {
            MacMiniPlayerTrackStage(track: track)
        } else {
            Image("MiuluSymbolVector")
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

    private func iconButton(
        _ systemName: String,
        active: Bool = false,
        isTransport: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: isTransport ? Self.transportSymbolSize : Self.buttonSymbolSize))
                .foregroundStyle(active ? appTheme.accentForeground : Color.primary)
                .frame(width: isTransport ? Self.transportButtonWidth : Self.buttonWidth, height: Self.buttonHeight)
                .contentShape(Rectangle())
                .playbackControlTransition(symbol: systemName, isActive: active)
        }
        .buttonStyle(PlaybackControlButtonStyle())
    }
}

private struct MacMiniPlayerVolumeSymbol: View {
    private static let symbols = [
        "speaker.slash.fill", "speaker.wave.1.fill",
        "speaker.wave.2.fill", "speaker.wave.3.fill"
    ]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var symbolWidths: [String: CGFloat] = [:]

    let volume: Double
    let pointSize: CGFloat

    private var symbol: String {
        if volume <= 0.001 { return Self.symbols[0] }
        if volume < 0.34 { return Self.symbols[1] }
        if volume < 0.67 { return Self.symbols[2] }
        return Self.symbols[3]
    }

    var body: some View {
        // Leading alignment keeps shared paths together. Add their opacity
        // during the fade so the speaker stays solid while new waves appear.
        ZStack(alignment: .leading) {
            ForEach(Self.symbols, id: \.self) { name in
                glyph(name)
                    .opacity(name == symbol ? 1 : 0)
                    .blendMode(.plusLighter)
            }
        }
        .compositingGroup()
        .frame(width: symbolWidths[symbol], alignment: .leading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: symbol)
        .accessibilityHidden(true)
    }

    private func glyph(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: pointSize))
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                symbolWidths[name] = width
            }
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
