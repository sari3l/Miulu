import SwiftUI
import SwiftData
#if os(macOS)
import AVKit
#endif

#if os(macOS)
private struct AirPlayRoutePicker: NSViewRepresentable {
    let player: AVPlayer
    let normalColor: NSColor?
    let activeColor: NSColor?

    init(
        player: AVPlayer,
        normalColor: NSColor? = .labelColor,
        activeColor: NSColor? = .systemPink
    ) {
        self.player = player
        self.normalColor = normalColor
        self.activeColor = activeColor
    }

    func makeNSView(context: Context) -> AVRoutePickerView {
        let routePicker = AVRoutePickerView()
        configure(routePicker)
        return routePicker
    }

    func updateNSView(_ routePicker: AVRoutePickerView, context: Context) {
        configure(routePicker)
    }

    private func configure(_ routePicker: AVRoutePickerView) {
        if routePicker.player !== player {
            routePicker.player = player
        }
        if routePicker.isRoutePickerButtonBordered {
            routePicker.isRoutePickerButtonBordered = false
        }
        if let normalColor {
            set(normalColor, for: .normal, on: routePicker)
            set(normalColor, for: .normalHighlighted, on: routePicker)
        }
        if let activeColor {
            set(activeColor, for: .active, on: routePicker)
            set(activeColor, for: .activeHighlighted, on: routePicker)
        }
    }

    private func set(
        _ color: NSColor,
        for state: AVRoutePickerView.ButtonState,
        on routePicker: AVRoutePickerView
    ) {
        if routePicker.routePickerButtonColor(for: state) != color {
            routePicker.setRoutePickerButtonColor(color, for: state)
        }
    }
}

private struct AirPlayButton: View {
    let player: AVPlayer

    var body: some View {
        AirPlayRoutePicker(
            player: player,
            normalColor: .clear,
            activeColor: .clear
        )
        .frame(width: 28, height: 28)
        .overlay {
            Image(systemName: "airplayaudio")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 28, height: 28)
                .allowsHitTesting(false)
        }
    }
}
#endif

struct MiniPlayerView: View {
    @Environment(PlayerController.self) private var player
#if os(iOS)
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
#endif

    private var isInline: Bool {
#if os(iOS)
        placement == .inline
#else
        false
#endif
    }

    var body: some View {
        HStack(spacing: isInline ? 8 : 12) {
            Button {
                player.presentNowPlaying()
            } label: {
                HStack(spacing: 10) {
                    artwork(size: isInline ? 28 : 40)
                    Text(player.currentTrack?.name ?? "未在播放")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if player.currentTrack != nil {
                Button(action: player.toggle) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 30, height: 36)
                }
                .buttonStyle(.plain)
                .disabled(player.currentTrack == nil)

                if !isInline {
                    Button(action: player.next) {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                            .frame(width: 30, height: 36)
                    }
                    .buttonStyle(.plain)
                    .disabled(player.currentTrack == nil)
                }
            } else {
                Image(systemName: "play.fill")
                    .font(.title3)
                    .frame(width: 30, height: 36)
                    .foregroundStyle(.secondary)
                if !isInline {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                        .frame(width: 30, height: 36)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, isInline ? 6 : 8)
    }

    @ViewBuilder
    private func artwork(size: CGFloat) -> some View {
        if let track = player.currentTrack {
            ArtworkView(
                seed: track.coverSeed,
                url: track.coverURL,
                cornerRadius: 6,
                showsNote: false,
                targetSize: size
            )
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.quaternary)
                .frame(width: size, height: size)
                .overlay {
                    Image(systemName: "music.note")
                        .font(size > 32 ? .body.weight(.semibold) : .caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
        }
    }
}

struct MacMiniPlayerView: View {
    private static let horizontalMargin: CGFloat = 30
    private static let leftControlSpacing: CGFloat = 5
    private static let leftControlWidth: CGFloat = 132
    private static let maximumWidth: CGFloat = 700

    @Environment(PlayerController.self) private var player
    @Environment(\.appTheme) private var appTheme
    @State private var isLogoHovering = false
    @State private var isVolumeExpanded = false

    var body: some View {
        @Bindable var player = player
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: Self.leftControlSpacing) {
                    iconButton("shuffle", active: player.isShuffled) {
                        player.isShuffled.toggle()
                    }
                    iconButton("backward.fill") { player.previous() }
                    Button(action: player.toggle) {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .disabled(player.currentTrack == nil)
                    iconButton("forward.fill") { player.next() }
                    iconButton(repeatSymbol, active: player.repeatMode != .off) {
                        player.cycleRepeat()
                    }
                }
                .frame(width: Self.leftControlWidth)
                .opacity(player.currentTrack == nil ? 0.38 : 1)
                .disabled(player.currentTrack == nil)

                centerStage
                    .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)

                HStack(spacing: 5) {
                    ZStack(alignment: .trailing) {
                        if isVolumeExpanded {
                            Slider(value: $player.volume, in: 0...1)
                                .frame(width: 78)
                                .controlSize(.small)
                                .accessibilityLabel("音量")
                                .transition(
                                    .move(edge: .trailing)
                                        .combined(with: .opacity)
                                )
                        } else {
                            HStack(spacing: 5) {
                                iconButton(
                                    "quote.bubble",
                                    active: player.isInspectorPresented && player.inspector == .lyrics
                                ) {
                                    player.toggleLyrics()
                                }
                                iconButton(
                                    "list.bullet",
                                    active: player.isInspectorPresented && player.inspector == .queue
                                ) {
                                    player.toggleQueue()
                                }
#if os(macOS)
                                AirPlayRoutePicker(
                                    player: player.routePlayer,
                                    activeColor: NSColor(appTheme.tint)
                                )
                                    .frame(width: 28, height: 28)
                                    .accessibilityLabel("隔空播放")
                                    .help("选择隔空播放设备")
#endif
                            }
                            .transition(.opacity)
                        }
                    }
                    .frame(width: 78, height: 28, alignment: .trailing)
                    .clipped()

                    Button {
                        withAnimation(.smooth(duration: 0.24, extraBounce: 0)) {
                            isVolumeExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: volumeSymbol)
                            .foregroundStyle(.primary)
                            .frame(width: 20, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isVolumeExpanded ? "收起音量控制" : "展开音量控制")
                    .accessibilityValue("\(Int((player.volume * 100).rounded()))%")
                    .help(isVolumeExpanded ? "收起音量控制" : "调整音量")
                }
                .frame(width: 103, alignment: .trailing)
                .animation(
                    .smooth(duration: 0.24, extraBounce: 0),
                    value: isVolumeExpanded
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 1)
            .frame(maxWidth: Self.maximumWidth)
            .elkGlass()
            .contentShape(.interaction, Capsule())
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, Self.horizontalMargin)
            Color.clear.frame(height: 4).allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var centerStage: some View {
        if let track = player.currentTrack {
            MacMiniPlayerTrackStage(track: track)
        } else {
            Button(action: player.presentNowPlaying) {
                ZStack {
                    HStack(spacing: 5) {
                        Image(systemName: "music.note")
                        Text("elk")
                            .tracking(-0.6)
                    }
                    .foregroundStyle(.secondary.opacity(0.85))
                    .scaleEffect(isLogoHovering ? 1.05 : 1)
                    .brightness(isLogoHovering ? -0.12 : 0)

                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(.primary)
                        .opacity(isLogoHovering ? 1 : 0)
                        .scaleEffect(isLogoHovering ? 1 : 0.86)
                        .accessibilityHidden(true)
                }
                .font(.title2.weight(.bold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
                .onHover { hovering in
                    isLogoHovering = hovering
                }
                .animation(.easeInOut(duration: 0.2), value: isLogoHovering)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开播放页")
            .help("打开播放页")
        }
    }

    private var repeatSymbol: String {
        player.repeatMode == .one ? "repeat.1" : "repeat"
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
        }
        .buttonStyle(.plain)
    }
}

private struct MacMiniPlayerTrackStage: View {
    private static let secondaryActionsMinimumWidth: CGFloat = 260

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appTheme) private var appTheme
    @State private var isHovering = false
    @State private var isArtworkHovering = false
    @State private var isProgressExpanded = false
    @State private var progressPreviewTime: TimeInterval?
    @State private var favoriteErrorMessage = ""
    @State private var isShowingFavoriteError = false

    let track: Track

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                ZStack {
                    trackDetailsView(
                        showsSecondaryActions:
                            geometry.size.width >= Self.secondaryActionsMinimumWidth
                    )
                    .blur(radius: isProgressExpanded ? 3.5 : 0)
                    .opacity(isProgressExpanded ? 0.16 : 1)
                    .allowsHitTesting(!isProgressExpanded)
                    .accessibilityHidden(isProgressExpanded)

                    progressTimingView
                        .opacity(isProgressExpanded ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .frame(height: 38)
                .frame(maxHeight: .infinity, alignment: .top)

                MacPlaybackProgressView(
                    isExpanded: $isProgressExpanded,
                    previewTime: $progressPreviewTime
                )
            }
        }
        .frame(height: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if !hovering, isProgressExpanded {
                isProgressExpanded = false
                progressPreviewTime = nil
            }
        }
        .animation(
            .smooth(duration: 0.18, extraBounce: 0),
            value: isFavoriteToggleVisible
        )
        .animation(
            .smooth(duration: 0.18, extraBounce: 0),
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
                    .scaleEffect(isArtworkHovering ? 1.06 : 1)
                    .brightness(isArtworkHovering ? -0.14 : 0)

                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.75), radius: 2, y: 1)
                        .opacity(isArtworkHovering ? 1 : 0)
                        .scaleEffect(isArtworkHovering ? 1 : 0.86)
                        .accessibilityHidden(true)
                }
                .frame(width: 38, height: 38)
                .clipShape(.rect(cornerRadius: 6))
                .contentShape(.rect(cornerRadius: 6))
                .onHover { hovering in
                    isArtworkHovering = hovering
                }
                .animation(.easeInOut(duration: 0.2), value: isArtworkHovering)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开\(track.name)的播放页")
            .help("打开播放页")

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(track.name)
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
                    }
                    .buttonStyle(.plain)
                    .opacity(isFavoriteToggleVisible ? 1 : 0)
                    .allowsHitTesting(isFavoriteToggleVisible)
                    .accessibilityHidden(!isFavoriteToggleVisible)
                    .accessibilityLabel(track.isFavorite ? "取消喜欢\(track.name)" : "喜欢\(track.name)")
                    .help(track.isFavorite ? "取消喜欢" : "喜欢")
                }
                Text(subtitle)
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

    private var progressTimingView: some View {
        HStack(spacing: 8) {
            Text(displayedTime.mmss)
            Spacer(minLength: 0)
            Text("−\(remainingTime.mmss)")
        }
        .font(.callout.weight(.semibold).monospacedDigit())
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        .offset(y: 3)
        .accessibilityHidden(true)
    }

    private var isFavoriteToggleVisible: Bool {
        track.isFavorite || isHovering
    }

    private var displayedTime: TimeInterval {
        progressPreviewTime ?? player.currentTime
    }

    private var remainingTime: TimeInterval {
        max(player.duration - displayedTime, 0)
    }

    private var subtitle: String {
        guard !track.albumName.isEmpty else { return track.artistName }
        return "\(track.artistName) — \(track.albumName)"
    }

    private func toggleFavorite() {
        do {
            try library.toggleFavorite(track, in: modelContext)
        } catch {
            modelContext.rollback()
            favoriteErrorMessage = error.localizedDescription
            isShowingFavoriteError = true
        }
    }
}

private struct MacPlaybackProgressView: View {
    private static let hoverExpansionDelay: Duration = .seconds(1)

    @Environment(PlayerController.self) private var player
    @Binding var isExpanded: Bool
    @Binding var previewTime: TimeInterval?
    @State private var isHovering = false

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
        .frame(height: 9)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
        .task(id: isHovering) {
            guard isHovering, !isExpanded else { return }
            try? await Task.sleep(for: Self.hoverExpansionDelay)
            guard !Task.isCancelled, isHovering, !isExpanded else { return }
            isExpanded = true
        }
        .animation(.smooth(duration: 0.18, extraBounce: 0), value: isExpanded)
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

struct LyricsInspectorView: View {
    var body: some View {
        SynchronizedLyricsView(presentation: .inspector)
    }
}

enum QueueInspectorPresentation: Equatable {
    case inspector
    case nowPlaying
}

private enum QueuePanelMode: Equatable {
    case autoplay
    case automix

    var title: String {
        switch self {
        case .autoplay: "自动连播"
        case .automix: "自动过渡"
        }
    }

    var subtitle: String {
        switch self {
        case .autoplay: "将播放类似歌曲"
        case .automix: "让歌曲之间自然衔接"
        }
    }

}

private struct QueuePanelModeIcon: View {
    let mode: QueuePanelMode

    var body: some View {
        switch mode {
        case .autoplay:
            Image(systemName: "infinity")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 22, height: 18)
        case .automix:
            HStack(spacing: -6) {
                Circle().strokeBorder(lineWidth: 2.8)
                Circle().strokeBorder(lineWidth: 2.8)
            }
            .frame(width: 22, height: 16)
            .compositingGroup()
        }
    }
}

struct QueueInspectorView: View {
    static let preferredInspectorWidth: CGFloat = 300

    let presentation: QueueInspectorPresentation
    let topContentInset: CGFloat

    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(PlayerController.self) private var player
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var selectedMode = QueuePanelMode.autoplay

    init(
        presentation: QueueInspectorPresentation = .inspector,
        topContentInset: CGFloat? = nil
    ) {
        self.presentation = presentation
        self.topContentInset = topContentInset
            ?? (presentation == .nowPlaying ? 16 : 10)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                modeControls
                modeDescription

                Divider()
                    .overlay(dividerColor)

                if player.sessionPlaybackHistory.isEmpty, player.upcoming.isEmpty {
                    ContentUnavailableView(
                        "自动连播队列为空",
                        systemImage: "infinity",
                        description: Text("播放歌曲后，相似歌曲会显示在这里。")
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 28)
                } else {
                    if !player.sessionPlaybackHistory.isEmpty {
                        sectionHeader("历史播放")

                        ForEach(player.sessionPlaybackHistory.reversed()) { event in
                            InspectorQueueRow(
                                track: event.track,
                                placement: .history,
                                playlists: playlists
                            )
                            rowDivider
                        }
                    }

                    if !player.upcoming.isEmpty {
                        if !player.sessionPlaybackHistory.isEmpty {
                            HStack(spacing: 8) {
                                Text("继续播放")
                                    .font(.headline)
                                Spacer(minLength: 0)
                                Button("清除", role: .destructive) {
                                    player.clearUpcoming()
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(appTheme.accentText(in: colorScheme))
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 34)

                            Divider()
                                .overlay(dividerColor)
                        }

                        ForEach(player.upcoming) { track in
                            InspectorQueueRow(
                                track: track,
                                placement: .upcoming,
                                playlists: playlists
                            )
                            rowDivider
                        }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .contentMargins(
            .bottom,
            16,
            for: .scrollContent
        )
        .background {
            panelBackground
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(height: 34)
    }

    private var rowDivider: some View {
        Divider()
            .overlay(dividerColor)
            .padding(.leading, 62)
            .padding(.trailing, 16)
    }

    private var modeControls: some View {
        HStack(spacing: 8) {
            modeButton(.autoplay)
            modeButton(.automix)
        }
        .padding(.horizontal, 10)
        .padding(.top, topContentInset)
        .padding(.bottom, 12)
    }

    private func modeButton(_ mode: QueuePanelMode) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedMode = mode
            }
        } label: {
            HStack(spacing: 7) {
                QueuePanelModeIcon(mode: mode)
                if presentation == .nowPlaying {
                    Text(mode.title)
                        .font(.body.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(modeForegroundStyle)
        .background(modeBackgroundStyle, in: Capsule())
        .overlay {
            if selectedMode == mode {
                Capsule()
                    .strokeBorder(modeSelectionStroke, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(mode.title)
        .accessibilityValue(selectedMode == mode ? "已选择" : "未选择")
        .accessibilityAddTraits(selectedMode == mode ? .isSelected : [])
        .help(mode.title)
    }

    private var modeDescription: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                QueuePanelModeIcon(mode: selectedMode)
                Text(selectedMode.title)
            }
            .font(.title3.weight(.bold))
            Text(selectedMode.subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .animation(.easeInOut(duration: 0.18), value: selectedMode)
    }

    private var modeBackgroundStyle: Color {
        switch presentation {
        case .inspector:
            appTheme.tint
        case .nowPlaying:
            .white.opacity(0.88)
        }
    }

    private var modeForegroundStyle: Color {
        presentation == .inspector ? .white : .black.opacity(0.88)
    }

    private var modeSelectionStroke: Color {
        presentation == .inspector
            ? .white.opacity(0.34)
            : .white.opacity(0.58)
    }

    private var dividerColor: Color {
        .primary.opacity(presentation == .inspector ? 0.12 : 0.16)
    }

    @ViewBuilder
    private var panelBackground: some View {
        switch presentation {
        case .inspector:
            Rectangle()
                .fill(.regularMaterial)
        case .nowPlaying:
            Color.black.opacity(0.08)
        }
    }
}

private enum InspectorQueuePlacement {
    case history
    case upcoming
}

private struct InspectorQueueRow: View {
    let track: Track
    let placement: InspectorQueuePlacement
    let playlists: [Playlist]

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    ArtworkView(
                        seed: track.coverSeed,
                        url: track.coverURL,
                        cornerRadius: 5,
                        showsNote: false,
                        targetSize: 34
                    )
                    .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(trackDetail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                actionsMenu
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .frame(width: 28, height: 34)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多歌曲操作")
            .accessibilityLabel("\(track.name)的更多歌曲操作")
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .contextMenu { actionsMenu }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var actionsMenu: some View {
        Button(action: play) {
            Label("播放", systemImage: "play.fill")
        }

        Button(action: playNext) {
            Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button(action: toggleFavorite) {
            Label(
                track.isFavorite ? "取消喜欢" : "喜欢",
                systemImage: track.isFavorite ? "heart.slash" : "heart"
            )
        }

        Menu {
            if addDestinations.isEmpty {
                Text("没有可添加的歌单")
                    .disabled(true)
            } else {
                ForEach(addDestinations) { playlist in
                    Button(playlist.name) {
                        add(to: playlist)
                    }
                }
            }
        } label: {
            Label("添加到", systemImage: "text.badge.plus")
        }

        if placement == .upcoming {
            Divider()
            Button(role: .destructive, action: removeFromQueue) {
                Label("从队列中移除", systemImage: "xmark")
            }
        }
    }

    private var trackDetail: String {
        let artist = track.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.albumName.trimmingCharacters(in: .whitespacesAndNewlines)

        switch (artist.isEmpty, album.isEmpty) {
        case (false, false): return "\(artist) — \(album)"
        case (false, true): return artist
        case (true, false): return album
        case (true, true): return "未知艺人"
        }
    }

    private var addDestinations: [Playlist] {
        library.eligibleDestinations(for: track, playlists: playlists)
    }

    private func play() {
        switch placement {
        case .history:
            player.play(track, context: modelContext)
        case .upcoming:
            player.playFromCurrentQueue(track, context: modelContext)
        }
    }

    private func playNext() {
        player.playNext(track, context: modelContext)
    }

    private func toggleFavorite() {
        do {
            try library.toggleFavorite(track, in: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func add(to playlist: Playlist) {
        Task { @MainActor in
            do {
                try await library.add(track, to: playlist, in: modelContext)
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func removeFromQueue() {
        player.removeFromQueue(track)
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

private struct ArtworkKeyLightBackdrop: View {
    let artworkReference: String?
    let fallbackSeed: String

    @State private var loadedPalette: LoadedArtworkBackdropPalette?

    var body: some View {
        let colors = resolvedColors

        ZStack {
            Color.black

            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    .init(0, 0), .init(0.52, 0), .init(1, 0),
                    .init(0, 0.48), .init(0.50, 0.43), .init(1, 0.52),
                    .init(0, 1), .init(0.48, 1), .init(1, 1),
                ],
                colors: [
                    colors[3], colors[1], colors[0],
                    colors[1], colors[0], colors[2],
                    colors[2], colors[3], colors[1],
                ]
            )
            .saturation(1.08)

            RadialGradient(
                colors: [colors[2].opacity(0.46), .clear],
                center: UnitPoint(x: 0.14, y: 0.12),
                startRadius: 0,
                endRadius: 760
            )
            .blendMode(.screen)

            RadialGradient(
                colors: [colors[0].opacity(0.30), .clear],
                center: UnitPoint(x: 0.88, y: 0.72),
                startRadius: 0,
                endRadius: 920
            )
            .blendMode(.screen)

            LinearGradient(
                colors: [
                    .white.opacity(0.045),
                    .clear,
                    .black.opacity(0.34),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            Color.black.opacity(artworkReference == nil ? 0.48 : 0.18)
        }
        .animation(.easeInOut(duration: 0.85), value: loadedPalette)
        .task(id: artworkReference) {
            await loadPalette()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }

    private var resolvedColors: [Color] {
        guard let loadedPalette,
              loadedPalette.reference == artworkReference,
              loadedPalette.palette.colors.count >= 4
        else {
            return ArtworkPalette.colors(from: fallbackSeed)
        }
        return loadedPalette.palette.colors.prefix(4).map {
            Color(red: $0.red, green: $0.green, blue: $0.blue)
        }
    }

    private func loadPalette() async {
        guard let artworkReference else {
            loadedPalette = nil
            return
        }
        let palette = await ArtworkBackdropPaletteProvider.shared.palette(
            for: artworkReference
        )
        guard !Task.isCancelled, let palette else { return }

        let loaded = LoadedArtworkBackdropPalette(
            reference: artworkReference,
            palette: palette
        )
        if loadedPalette != loaded {
            loadedPalette = loaded
        }
    }
}

private struct LoadedArtworkBackdropPalette: Equatable {
    let reference: String
    let palette: ArtworkBackdropPalette
}

#if os(macOS)
struct NowPlayingNavigationToolbarItems: ToolbarContent {
    @Environment(PlayerController.self) private var player

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                player.dismissNowPlaying()
            } label: {
                toolbarLabel("关闭", systemName: "xmark")
            }
            .controlSize(.regular)
            .padding(4)
            .buttonStyle(.plain)
            .glassEffect(.clear, in: .circle)
            .help("关闭播放页")
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private func toolbarLabel(_ title: String, systemName: String) -> some View {
        Label(title, systemImage: systemName)
            .labelStyle(.iconOnly)
            .font(.system(size: 15, weight: .medium))
            .frame(width: 28, height: 28)
    }
}

struct NowPlayingPrimaryActionToolbarItems: ToolbarContent {
    @Environment(PlayerController.self) private var player
    @State private var lastAudibleVolume = 0.8

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 5) {
                AirPlayButton(player: player.routePlayer)
                    .controlSize(.regular)
                    .accessibilityLabel("隔空播放")
                    .help("选择隔空播放设备")

                Divider()
                    .frame(height: 18)

                Slider(value: Bindable(player).volume, in: 0...1)
                    .frame(width: 120)
                    .controlSize(.small)
                    .tint(.white)
                    .accessibilityLabel("音量")

                Button {
                    toggleMuted()
                } label: {
                    toolbarLabel("静音", systemName: volumeSymbol)
                }
                .controlSize(.regular)
                .buttonStyle(.plain)
                .accessibilityValue(player.volume <= 0.001 ? "已静音" : "未静音")
                .help(player.volume <= 0.001 ? "恢复音量" : "静音")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .glassEffect(.clear, in: .capsule)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private func toolbarLabel(_ title: String, systemName: String) -> some View {
        Label(title, systemImage: systemName)
            .labelStyle(.iconOnly)
            .font(.system(size: 15, weight: .medium))
            .frame(width: 28, height: 28)
    }

    private func toggleMuted() {
        if player.volume > 0.001 {
            lastAudibleVolume = player.volume
            player.volume = 0
        } else {
            player.volume = lastAudibleVolume > 0.001 ? lastAudibleVolume : 0.8
        }
    }

    private var volumeSymbol: String {
        if player.volume <= 0.001 { return "speaker.slash.fill" }
        if player.volume < 0.33 { return "speaker.wave.1.fill" }
        if player.volume < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

struct MacNowPlayingView: View {
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appTheme) private var appTheme
    @State private var favoriteErrorMessage = ""
    @State private var isShowingFavoriteError = false

    var body: some View {
        GeometryReader { geometry in
            let toolbarInset = max(64, geometry.safeAreaInsets.top + 16)
            let panelWidth = player.nowPlayingPanel == nil
                ? 0
                : geometry.size.width * 0.5
            let stageWidth = geometry.size.width - panelWidth

            HStack(spacing: 0) {
                stage(availableSize: CGSize(width: stageWidth, height: geometry.size.height))
                    .frame(width: stageWidth, height: geometry.size.height)
                    .environment(\.colorScheme, .dark)
                if let panel = player.nowPlayingPanel {
                    Group {
                        switch panel {
                        case .lyrics:
                            SynchronizedLyricsView(presentation: .nowPlaying)
                                .padding(.top, toolbarInset)
                        case .queue:
                            QueueInspectorView(
                                presentation: .nowPlaying,
                                topContentInset: toolbarInset
                            )
                        }
                    }
                    .frame(width: panelWidth, height: geometry.size.height)
                    .environment(\.colorScheme, .dark)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(.easeInOut(duration: 0.22), value: player.nowPlayingPanel)
        }
        .background { backdrop }
        .overlay(alignment: .bottomTrailing) {
            accessoryCluster
                .padding(.trailing, 18)
                .padding(.bottom, 16)
        }
        .onExitCommand {
            player.dismissNowPlaying()
        }
        .alert("操作失败", isPresented: $isShowingFavoriteError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(favoriteErrorMessage)
        }
    }

    private var accessoryCluster: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 4) {
                accessoryButton(
                    title: "歌词",
                    systemName: "quote.bubble",
                    isActive: player.nowPlayingPanel == .lyrics,
                    action: player.toggleNowPlayingLyrics
                )
                accessoryButton(
                    title: "播放队列",
                    systemName: "list.bullet",
                    isActive: player.nowPlayingPanel == .queue,
                    action: player.toggleNowPlayingQueue
                )
            }
            .padding(4)
            .glassEffect(
                .regular.tint(.white.opacity(0.18)).interactive(),
                in: .capsule
            )
        }
    }

    private func accessoryButton(
        title: String,
        systemName: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)
                .background {
                    if isActive {
                        Circle()
                            .fill(.white.opacity(0.42))
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isActive ? "已显示" : "已隐藏")
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(isActive ? "隐藏\(title)" : "显示\(title)")
    }

    private var backdrop: some View {
        ArtworkKeyLightBackdrop(
            artworkReference: player.currentTrack?.coverURL,
            fallbackSeed: player.currentTrack?.coverSeed ?? "elk"
        )
    }

    private func stage(availableSize: CGSize) -> some View {
        let widthBasedArtworkSide = min(max(availableSize.width * 0.42, 260), 520)
        let artworkSide = min(widthBasedArtworkSide, availableSize.height * 0.46)
        let contentWidth = min(max(artworkSide * 1.36, 300), 720)

        return VStack(alignment: .leading, spacing: 16) {
            Spacer(minLength: 24)
            artworkCard(size: artworkSide)
                .frame(width: artworkSide, height: artworkSide)
                .frame(maxWidth: .infinity, alignment: .center)
            HStack(alignment: .bottom, spacing: 16) {
                trackMetadata
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)

                if let track = player.currentTrack {
                    HStack(spacing: 8) {
                        favoriteButton(for: track)
                        CurrentTrackActionsMenu(track: track)
                    }
                }
            }
            VStack(spacing: 6) {
                Slider(
                    value: Binding(
                        get: { player.currentTime },
                        set: { player.seek($0) }
                    ),
                    in: 0...max(player.duration, 1)
                )
                .tint(.white.opacity(0.85))
                ZStack {
                    HStack {
                        Text(player.currentTrack == nil ? "--:--" : player.currentTime.mmss)
                        Spacer()
                        Text(player.currentTrack == nil ? "--:--" : player.duration.mmss)
                    }

                    PlaybackQualityMenu()
                        .opacity(player.currentTrack == nil ? 0 : 1)
                        .allowsHitTesting(player.currentTrack != nil)
                        .accessibilityHidden(player.currentTrack == nil)
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
            }
            .disabled(player.currentTrack == nil)

            HStack(spacing: 0) {
                transportButton("shuffle", active: player.isShuffled) {
                    player.isShuffled.toggle()
                }
                Spacer(minLength: 28)
                transportButton("backward.fill") { player.previous() }
                Spacer(minLength: 28)
                Button(action: player.toggle) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 28))
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .disabled(player.currentTrack == nil)
                Spacer(minLength: 28)
                transportButton("forward.fill") { player.next() }
                Spacer(minLength: 28)
                transportButton(player.repeatMode == .one ? "repeat.1" : "repeat", active: player.repeatMode != .off) {
                    player.cycleRepeat()
                }
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: 24)
        }
        .frame(width: contentWidth, height: availableSize.height)
        .foregroundStyle(.white)
        .frame(width: availableSize.width, height: availableSize.height, alignment: .center)
    }

    private var trackMetadata: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(player.currentTrack?.name ?? "未在播放")
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)

            Text(player.currentTrack.map(trackSubtitle) ?? " ")
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(player.currentTrack == nil ? 0 : 1)

            ZStack(alignment: .leading) {
                if !player.sourceCaption.isEmpty {
                    Text(player.sourceCaption)
                        .id(player.sourceCaption)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .transition(
                            .opacity.combined(with: .offset(y: 4))
                        )
                }
            }
            .frame(height: 16, alignment: .leading)
            .animation(
                .easeInOut(duration: 0.24),
                value: player.sourceCaption
            )
        }
        .accessibilityElement(children: .combine)
    }

    private func favoriteButton(for track: Track) -> some View {
        Button {
            toggleFavorite(track)
        } label: {
            Image(systemName: track.isFavorite ? "star.fill" : "star")
                .font(.body.weight(.semibold))
                .foregroundStyle(track.isFavorite ? appTheme.accentForeground : Color.primary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(track.isFavorite ? "取消喜欢" : "喜欢")
        .help(track.isFavorite ? "取消喜欢" : "喜欢")
    }

    private func toggleFavorite(_ track: Track) {
        do {
            try library.toggleFavorite(track, in: modelContext)
        } catch {
            modelContext.rollback()
            favoriteErrorMessage = error.localizedDescription
            isShowingFavoriteError = true
        }
    }

    private func trackSubtitle(_ track: Track) -> String {
        guard !track.albumName.isEmpty else { return track.artistName }
        return "\(track.artistName) — \(track.albumName)"
    }

    private func artworkCard(size: CGFloat) -> some View {
        Group {
            if let track = player.currentTrack {
                ArtworkView(
                    seed: track.coverSeed,
                    url: track.coverURL,
                    cornerRadius: 14,
                    showsNote: false,
                    targetSize: size
                )
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.88))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: 72, weight: .regular))
                            .foregroundStyle(.gray.opacity(0.55))
                    }
            }
        }
        .shadow(color: .black.opacity(0.28), radius: 18, y: 10)
    }

    private func transportButton(_ systemName: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .foregroundStyle(
                    active ? appTheme.accentForeground : Color.white.opacity(0.78)
                )
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
    }
}

#endif

struct NowPlayingView: View {
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var appTheme
    @State private var favoriteErrorMessage = ""
    @State private var isShowingFavoriteError = false

    var body: some View {
        ZStack {
            ArtworkKeyLightBackdrop(
                artworkReference: player.currentTrack?.coverURL,
                fallbackSeed: player.currentTrack?.coverSeed ?? "elk"
            )

            GeometryReader { geometry in
                if usesWideLayout(in: geometry.size) {
                    wideLayout(in: geometry)
                } else {
                    compactLayout(in: geometry)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("完成") { dismiss() }
            }
        }
        .alert("操作失败", isPresented: $isShowingFavoriteError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(favoriteErrorMessage)
        }
        .environment(\.colorScheme, .dark)
    }

    private func usesWideLayout(in size: CGSize) -> Bool {
        size.width >= 900 && size.height >= 650 && size.width >= size.height * 1.15
    }

    private func wideLayout(in geometry: GeometryProxy) -> some View {
        let size = geometry.size
        let horizontalInset = max(28, size.width * 0.035)
        let columnSpacing = max(36, size.width * 0.045)
        let leftColumnWidth = size.width * 0.30
        let artworkSize = min(size.width * 0.24, size.height * 0.44)
        let topInset = geometry.safeAreaInsets.top + max(56, min(72, size.height * 0.08))
        let playerBottomInset = geometry.safeAreaInsets.bottom
        let lyricsHeight = max(0, size.height - topInset)
        let playerHeight = max(
            0,
            size.height - geometry.safeAreaInsets.top - playerBottomInset
        )

        return HStack(alignment: .bottom, spacing: columnSpacing) {
            VStack(spacing: 0) {
                Spacer(minLength: 16)
                playerContent(artworkSize: artworkSize, spacing: 18)
                Spacer(minLength: 16)
            }
            .frame(width: leftColumnWidth, height: playerHeight)
            .padding(.bottom, playerBottomInset)

            lyricsView(height: lyricsHeight)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, horizontalInset)
        .frame(width: size.width, height: size.height, alignment: .bottom)
    }

    private func compactLayout(in geometry: GeometryProxy) -> some View {
        let size = geometry.size
        let horizontalInset: CGFloat = 28
        let artworkSize = min(
            340,
            max(160, min(size.width - horizontalInset * 2, size.height * 0.42))
        )
        let lyricsHeight = min(260, max(220, size.height * 0.28))
        let bottomInset = max(12, geometry.safeAreaInsets.bottom)

        return VStack(spacing: 12) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 24) {
                    Capsule()
                        .fill(.white.opacity(0.35))
                        .frame(width: 36, height: 5)
                        .padding(.top, 8)

                    playerContent(artworkSize: artworkSize, spacing: 18)
                }
                .padding(.horizontal, horizontalInset)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }

            lyricsView(height: lyricsHeight)
                .padding(.horizontal, horizontalInset)
        }
        .padding(.bottom, bottomInset)
        .frame(width: size.width, height: size.height)
    }

    private func playerContent(artworkSize: CGFloat, spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            ArtworkView(
                seed: player.currentTrack?.coverSeed ?? "elk",
                url: player.currentTrack?.coverURL,
                cornerRadius: 16,
                showsNote: player.currentTrack == nil,
                targetSize: artworkSize
            )
            .frame(width: artworkSize, height: artworkSize)
            .scaleEffect(player.isPlaying ? 1 : 0.86)
            .shadow(
                color: .black.opacity(player.isPlaying ? 0.45 : 0.2),
                radius: player.isPlaying ? 36 : 12,
                y: 18
            )
            .animation(.spring(duration: 0.45), value: player.isPlaying)

            trackDetails
            progressControls
            transportControls
            playbackModeControls
        }
    }

    private var trackDetails: some View {
        VStack(spacing: 6) {
            Text(player.currentTrack?.name ?? "未在播放")
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)
            Text(player.currentTrack?.artistName ?? "")
                .font(.title3)
                .foregroundStyle(.white.opacity(0.8))
            if !player.sourceCaption.isEmpty {
                Text(player.sourceCaption)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .foregroundStyle(.white)
    }

    private var progressControls: some View {
        VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: { player.currentTime },
                    set: { player.seek($0) }
                ),
                in: 0...max(player.duration, 1)
            )
            .tint(.white)
            HStack {
                Text(player.currentTime.mmss)
                Spacer()
                Text(player.duration.mmss)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
        }
        .padding(.horizontal, 8)
    }

    private var transportControls: some View {
        HStack(spacing: 36) {
            Button(action: player.previous) {
                Image(systemName: "backward.fill").font(.title)
            }
            Button(action: player.toggle) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 44))
            }
            Button(action: player.next) {
                Image(systemName: "forward.fill").font(.title)
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    private var playbackModeControls: some View {
        HStack {
            Button(action: toggleFavorite) {
                Image(systemName: player.currentTrack?.isFavorite == true ? "heart.fill" : "heart")
                    .foregroundStyle(
                        player.currentTrack?.isFavorite == true
                            ? appTheme.accentForeground
                            : Color.white
                    )
            }
            .disabled(player.currentTrack == nil)
            .accessibilityLabel(player.currentTrack?.isFavorite == true ? "取消喜欢" : "喜欢")
            Spacer()
            Button {
                player.cycleRepeat()
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(
                        player.repeatMode == .off
                            ? Color.white.opacity(0.7)
                            : appTheme.accentForeground
                    )
            }
            Spacer()
            Button {
                player.isShuffled.toggle()
            } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(
                        player.isShuffled
                            ? appTheme.accentForeground
                            : Color.white.opacity(0.7)
                    )
            }
        }
        .font(.title3)
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
    }

    private func lyricsView(height: CGFloat) -> some View {
        SynchronizedLyricsView(presentation: .nowPlaying)
            .frame(height: height)
    }

    private func toggleFavorite() {
        guard let track = player.currentTrack else { return }
        do {
            try library.toggleFavorite(track, in: modelContext)
        } catch {
            modelContext.rollback()
            favoriteErrorMessage = error.localizedDescription
            isShowingFavoriteError = true
        }
    }
}
