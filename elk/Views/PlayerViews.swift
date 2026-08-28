import SwiftUI
import SwiftData
#if os(macOS)
import AVKit
#endif

#if os(macOS)
private struct AirPlayRoutePicker: NSViewRepresentable {
    let player: AVPlayer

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
        set(.labelColor, for: .normal, on: routePicker)
        set(.labelColor, for: .normalHighlighted, on: routePicker)
        set(.systemPink, for: .active, on: routePicker)
        set(.systemPink, for: .activeHighlighted, on: routePicker)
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
                    Text(player.currentTrack?.title ?? "未在播放")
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
            ArtworkView(seed: track.coverSeed, url: track.coverURL, cornerRadius: 6, showsNote: false)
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
    @Environment(PlayerController.self) private var player
    @State private var hoveringCenter = false

    var body: some View {
        @Bindable var player = player
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: 20).allowsHitTesting(false)
                HStack(spacing: 16) {
                    HStack(spacing: 14) {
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
                    .frame(width: 200)
                    .opacity(player.currentTrack == nil ? 0.38 : 1)
                    .disabled(player.currentTrack == nil)

                    Spacer(minLength: 8)

                    centerStage
                        .frame(minWidth: 160, maxWidth: 280)

                    Spacer(minLength: 8)

                    HStack(spacing: 12) {
                        iconButton("quote.bubble", active: player.inspector == .lyrics) {
                            player.toggleLyrics()
                        }
                        iconButton("list.bullet", active: player.inspector == .queue) {
                            player.toggleQueue()
                        }
#if os(macOS)
                        AirPlayRoutePicker(player: player.routePlayer)
                            .frame(width: 28, height: 28)
                            .accessibilityLabel("隔空播放")
                            .help("选择隔空播放设备")
#endif
                        Image(systemName: "speaker.wave.2.fill")
                            .foregroundStyle(.secondary)
                        Slider(value: $player.volume, in: 0...1)
                            .frame(width: 72)
                    }
                    .frame(width: 220, alignment: .trailing)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(width: 700)
                .elkGlass()
                .contentShape(.interaction, Capsule())
                Color.clear.frame(width: 20).allowsHitTesting(false)
            }
            Color.clear.frame(height: 14).allowsHitTesting(false)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var centerStage: some View {
        Button {
            player.presentNowPlaying()
        } label: {
            ZStack {
                if hoveringCenter {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.primary)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                } else {
                    HStack(spacing: 10) {
                        if let track = player.currentTrack {
                            ArtworkView(seed: track.coverSeed, url: track.coverURL, cornerRadius: 6, showsNote: false)
                                .frame(width: 36, height: 36)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                Text(track.artistName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        } else {
                            Image(systemName: "music.note")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.secondary.opacity(0.85))
                        }
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                hoveringCenter = hovering
            }
        }
        .help("打开播放页")
    }

    private var repeatSymbol: String {
        player.repeatMode == .one ? "repeat.1" : "repeat"
    }

    private func iconButton(_ systemName: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .foregroundStyle(active ? Color.pink : Color.primary)
                .frame(width: 20, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct LyricsInspectorView: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        VStack {
            Spacer()
            Text(lyricsText)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .inspectorColumnWidth(min: 220, ideal: 280, max: 420)
    }

    private var lyricsText: String {
        if let lyrics = player.currentTrack?.lyrics, !lyrics.isEmpty {
            return lyrics
        }
        return "播放歌曲后在这里查看歌词"
    }
}

struct QueueInspectorView: View {
    @Environment(PlayerController.self) private var player
    @State private var autoPlay = false
    @State private var crossfade = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                chip("infinity", "自动播放", autoPlay) { autoPlay.toggle() }
                chip("arrow.left.arrow.right", "交叉淡化", crossfade) { crossfade.toggle() }
            }

            HStack {
                Text("继续播放")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button("清除") {
                    player.clearUpcoming()
                }
                .foregroundStyle(.pink)
                .disabled(player.upcoming.isEmpty)
            }

            if player.upcoming.isEmpty {
                Spacer()
                Text("队列里还没有歌曲")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List {
                    ForEach(player.upcoming) { track in
                        TrackRow(track: track)
                    }
                }
                .listStyle(.plain)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .inspectorColumnWidth(min: 260, ideal: 320, max: 460)
    }

    private func chip(_ systemName: String, _ title: String, _ active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemName)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(active ? Color.pink.opacity(0.2) : Color.secondary.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? Color.pink : Color.secondary)
    }
}

#if os(macOS)
struct NowPlayingToolbarItems: ToolbarContent {
    @Environment(PlayerController.self) private var player
    @State private var lastVolume: Double = 0.8

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                player.dismissNowPlaying()
            } label: {
                toolbarLabel("关闭", systemName: "xmark")
            }
            .controlSize(.regular)
            .help("关闭播放页")

            Button {
                player.compactNowPlaying()
            } label: {
                toolbarLabel("缩略窗口", systemName: "rectangle.on.rectangle")
            }
            .controlSize(.regular)
            .help("切换到缩略窗口")
        }

        ToolbarSpacer(.flexible)

        ToolbarItemGroup(placement: .primaryAction) {
            AirPlayRoutePicker(player: player.routePlayer)
                .frame(width: 28, height: 28)
                .accessibilityLabel("隔空播放")
                .help("选择隔空播放设备")

            Slider(value: Bindable(player).volume, in: 0...1)
                .frame(width: 88)
                .controlSize(.small)
                .accessibilityLabel("音量")

            Button {
                toggleMuted()
            } label: {
                toolbarLabel("静音", systemName: volumeSymbol)
            }
            .controlSize(.regular)
            .accessibilityValue(player.volume <= 0.001 ? "已静音" : "未静音")
            .help(player.volume <= 0.001 ? "恢复音量" : "静音")
        }
    }

    private func toolbarLabel(_ title: String, systemName: String) -> some View {
        Label(title, systemImage: systemName)
            .labelStyle(.iconOnly)
            .font(.system(size: 15, weight: .medium))
            .frame(width: 28, height: 28)
    }

    private func toggleMuted() {
        if player.volume > 0.001 {
            lastVolume = player.volume
            player.volume = 0
        } else {
            player.volume = lastVolume > 0.001 ? lastVolume : 0.8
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

    var body: some View {
        GeometryReader { geometry in
            let panelVisible = player.nowPlayingPanel != .hidden
            let stageWidth = panelVisible ? geometry.size.width / 2 : geometry.size.width

            HStack(spacing: 0) {
                stage(availableSize: CGSize(width: stageWidth, height: geometry.size.height))
                    .frame(width: stageWidth, height: geometry.size.height)
                    .environment(\.colorScheme, .dark)
                if panelVisible {
                    Group {
                        switch player.nowPlayingPanel {
                        case .lyrics:
                            LyricsInspectorView()
                        case .queue:
                            QueueInspectorView()
                        case .hidden:
                            EmptyView()
                        }
                    }
                    .padding(.bottom, 72)
                    .frame(width: geometry.size.width / 2, height: geometry.size.height)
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
        let colors = ArtworkPalette.colors(from: player.currentTrack?.coverSeed ?? "elk")
        return ZStack {
            if player.currentTrack == nil {
                Color(white: 0.32)
            } else {
                MeshGradient(
                    width: 2,
                    height: 2,
                    points: [
                        .init(0, 0), .init(1, 0),
                        .init(0, 1), .init(1, 1),
                    ],
                    colors: colors
                )
                Color.black.opacity(0.38)
            }
        }
        .ignoresSafeArea()
    }

    private func stage(availableSize: CGSize) -> some View {
        let widthBasedArtworkSide = min(max(availableSize.width * 0.42, 260), 520)
        let artworkSide = min(widthBasedArtworkSide, availableSize.height * 0.46)
        let contentWidth = min(max(artworkSide * 1.36, 300), 720)

        return VStack(alignment: .leading, spacing: 16) {
            Spacer(minLength: 24)
            artworkCard
                .frame(width: artworkSide, height: artworkSide)
                .frame(maxWidth: .infinity, alignment: .center)
            VStack(alignment: .leading, spacing: 4) {
                Text(player.currentTrack?.title ?? "未在播放")
                    .font(.title2.weight(.semibold))
                if let artist = player.currentTrack?.artistName {
                    Text(artist).foregroundStyle(.white.opacity(0.7))
                }
                if !player.sourceCaption.isEmpty {
                    Text(player.sourceCaption)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.45))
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
                HStack {
                    Text(player.currentTrack == nil ? "--:--" : player.currentTime.mmss)
                    Spacer()
                    Text(player.currentTrack == nil ? "--:--" : player.duration.mmss)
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

    private var artworkCard: some View {
        Group {
            if let track = player.currentTrack {
                ArtworkView(seed: track.coverSeed, url: track.coverURL, cornerRadius: 14, showsNote: false)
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
                .foregroundStyle(active ? Color.pink : Color.white.opacity(0.78))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
    }
}

struct MacCompactNowPlayingView: View {
    @Environment(PlayerController.self) private var player
    @State private var hovering = false
    @State private var showVolume = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if hovering || showVolume {
                        compactChrome
                            .padding(.top, 10)
                            .padding(.horizontal, 12)
                            .transition(.opacity)
                    }
                }

            VStack(spacing: 10) {
                compactProgress
                compactTransport
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
            .padding(.top, 4)
            .background(.windowBackground)
        }
        .containerBackground(for: .window) {
            compactArtwork
                .ignoresSafeArea()
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                self.hovering = hovering
            }
        }
    }

    private var compactArtwork: some View {
        Group {
            if let track = player.currentTrack {
                ArtworkView(seed: track.coverSeed, url: track.coverURL, cornerRadius: 0, showsNote: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack {
                    Color.clear
                    Image(systemName: "music.note")
                        .font(.system(size: 54, weight: .regular))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var compactChrome: some View {
        GlassEffectContainer(spacing: 8) {
            HStack {
                Spacer(minLength: 72)
                Button("放大", systemImage: "arrow.up.left.and.arrow.down.right") {
                    player.presentNowPlaying()
                }
                ControlGroup {
                    Button("歌词", systemImage: "quote.bubble") {
                        player.toggleNowPlayingLyrics()
                    }
                    Button("播放队列", systemImage: "list.bullet") {
                        player.toggleNowPlayingQueue()
                    }
                    AirPlayRoutePicker(player: player.routePlayer)
                        .frame(width: 28, height: 28)
                        .accessibilityLabel("隔空播放")
                        .help("选择隔空播放设备")
                    Button("音量", systemImage: "speaker.wave.2.fill") {
                        showVolume.toggle()
                    }
                    .popover(isPresented: $showVolume, arrowEdge: .bottom) {
                        Slider(value: Bindable(player).volume, in: 0...1)
                            .frame(width: 130)
                            .padding(12)
                    }
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .tint(.primary)
        }
    }

    private var compactProgress: some View {
        VStack(spacing: 2) {
            Slider(
                value: Binding(
                    get: { player.currentTime },
                    set: { player.seek($0) }
                ),
                in: 0...max(player.duration, 1)
            )
            .controlSize(.small)
            HStack {
                Text(player.currentTrack == nil ? "--:--" : player.currentTime.mmss)
                Spacer()
                Text(player.currentTrack == nil ? "--:--" : player.duration.mmss)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.tertiary)
        }
        .disabled(player.currentTrack == nil)
    }

    private var compactTransport: some View {
        HStack {
            compactTransportButton("shuffle", active: player.isShuffled) {
                player.isShuffled.toggle()
            }
            Spacer()
            compactTransportButton("backward.fill") { player.previous() }
            Spacer()
            Button(action: player.toggle) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 26, weight: .regular))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .disabled(player.currentTrack == nil)
            Spacer()
            compactTransportButton("forward.fill") { player.next() }
            Spacer()
            compactTransportButton(player.repeatMode == .one ? "repeat.1" : "repeat", active: player.repeatMode != .off) {
                player.cycleRepeat()
            }
        }
        .foregroundStyle(.secondary)
    }

    private func compactTransportButton(_ systemName: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .foregroundStyle(active ? Color.pink : Color.secondary)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
    }
}
#endif

struct NowPlayingView: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var player = player
        let colors = ArtworkPalette.colors(from: player.currentTrack?.coverSeed ?? "elk")

        ZStack {
            LinearGradient(colors: [colors[1], colors[3], .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .overlay(.black.opacity(0.25))

            VStack(spacing: 24) {
                Capsule()
                    .fill(.white.opacity(0.35))
                    .frame(width: 36, height: 5)
                    .padding(.top, 8)

                Spacer(minLength: 0)

                ArtworkView(
                    seed: player.currentTrack?.coverSeed ?? "elk",
                    url: player.currentTrack?.coverURL,
                    cornerRadius: 16,
                    showsNote: player.currentTrack == nil
                )
                .frame(maxWidth: 340)
                .aspectRatio(1, contentMode: .fit)
                .scaleEffect(player.isPlaying ? 1 : 0.86)
                .shadow(color: .black.opacity(player.isPlaying ? 0.45 : 0.2), radius: player.isPlaying ? 36 : 12, y: 18)
                .animation(.spring(duration: 0.45), value: player.isPlaying)

                VStack(spacing: 6) {
                    Text(player.currentTrack?.title ?? "未在播放")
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

                HStack {
                    Button {
                        player.currentTrack?.isFavorite.toggle()
                    } label: {
                        Image(systemName: player.currentTrack?.isFavorite == true ? "heart.fill" : "heart")
                            .foregroundStyle(player.currentTrack?.isFavorite == true ? Color.pink : Color.white)
                    }
                    Spacer()
                    Button {
                        player.cycleRepeat()
                    } label: {
                        Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                            .foregroundStyle(player.repeatMode == .off ? Color.white.opacity(0.7) : Color.pink)
                    }
                    Spacer()
                    Button {
                        player.isShuffled.toggle()
                    } label: {
                        Image(systemName: "shuffle")
                            .foregroundStyle(player.isShuffled ? Color.pink : Color.white.opacity(0.7))
                    }
                }
                .font(.title3)
                .buttonStyle(.plain)
                .padding(.horizontal, 12)

                if let lyrics = player.currentTrack?.lyrics, !lyrics.isEmpty {
                    Text(lyrics)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .padding(.top, 8)
                }

                Spacer(minLength: 0)
            }
            .padding(28)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("完成") { dismiss() }
            }
        }
    }
}
