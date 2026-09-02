#if os(macOS)
import AppKit
import SwiftUI

enum DesktopLyricsPreference {
    static let storageKey = "elk.desktopLyrics.enabled.v1"
}

@MainActor
final class DesktopLyricsPanelController: NSObject, NSWindowDelegate {
    private static let frameAutosaveName = "ElkDesktopLyricsPanel"
    private static let defaultSize = CGSize(width: 660, height: 118)

    private let player: PlayerController
    private var panel: DesktopLyricsPanel?
    private var screenParametersObserver: NSObjectProtocol?

    init(player: PlayerController) {
        self.player = player
        super.init()
    }

    deinit {
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
        }
    }

    func syncWithStoredPreference() {
        sync(with: UserDefaults.standard.bool(forKey: DesktopLyricsPreference.storageKey))
    }

    func sync(with isEnabled: Bool) {
        if isEnabled {
            show()
        } else {
            hide()
        }
    }

    private func show() {
        let panel = panel ?? makePanel()
        constrainToVisibleScreen(panel)
        panel.orderFrontRegardless()
    }

    private func hide() {
        panel?.orderOut(nil)
    }

    private func disable() {
        UserDefaults.standard.set(false, forKey: DesktopLyricsPreference.storageKey)
        hide()
    }

    private func makePanel() -> DesktopLyricsPanel {
        let panel = DesktopLyricsPanel(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.delegate = self
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.animationBehavior = .utilityWindow

        let rootView = AppThemeContainer(drawsBackground: false) {
            DesktopLyricsPanelView { [weak self] in
                self?.disable()
            }
        }
        .environment(player)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView

        let restoredFrame = panel.setFrameUsingName(Self.frameAutosaveName)
        panel.setFrameAutosaveName(Self.frameAutosaveName)
        if !restoredFrame {
            placeAtDefaultPosition(panel)
        }

        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                self.constrainToVisibleScreen(panel)
            }
        }

        self.panel = panel
        return panel
    }

    private func placeAtDefaultPosition(_ panel: NSPanel) {
        guard let visibleFrame = NSScreen.main?.visibleFrame else { return }
        let origin = NSPoint(
            x: visibleFrame.midX - panel.frame.width / 2,
            y: visibleFrame.minY + 72
        )
        panel.setFrameOrigin(origin)
    }

    private func constrainToVisibleScreen(_ panel: NSPanel) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let targetScreen = panel.screen
            ?? screens.max { lhs, rhs in
                lhs.visibleFrame.intersection(panel.frame).area
                    < rhs.visibleFrame.intersection(panel.frame).area
            }
            ?? screens[0]
        let visibleFrame = targetScreen.visibleFrame
        let maximumX = max(visibleFrame.minX, visibleFrame.maxX - panel.frame.width)
        let maximumY = max(visibleFrame.minY, visibleFrame.maxY - panel.frame.height)
        let origin = NSPoint(
            x: min(max(panel.frame.minX, visibleFrame.minX), maximumX),
            y: min(max(panel.frame.minY, visibleFrame.minY), maximumY)
        )
        if origin != panel.frame.origin {
            panel.setFrameOrigin(origin)
        }
    }
}

private final class DesktopLyricsPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private extension NSRect {
    var area: CGFloat {
        guard !isNull, !isInfinite else { return 0 }
        return width * height
    }
}

private struct DesktopLyricsPanelView: View {
    @Environment(\.appTheme) private var theme
    @Environment(PlayerController.self) private var player
    @State private var isHovering = false

    let onClose: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image("ELKSymbolTemplate")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(theme.accentForeground)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            DesktopLyricsText(
                identity: lyricIdentity,
                primary: primaryText,
                secondary: secondaryText,
                isPlaceholder: isPlaceholder
            )

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(isHovering ? 1 : 0)
            .allowsHitTesting(isHovering)
            .accessibilityLabel("关闭桌面歌词")
            .help("关闭桌面歌词")
        }
        .padding(.horizontal, 18)
        .frame(width: 660, height: 108)
        .background {
            DesktopLyricsBackground(theme: theme)
        }
        .contentShape(.rect(cornerRadius: 20))
        .gesture(WindowDragGesture())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                isHovering = hovering
            }
        }
        .padding(.vertical, 5)
    }

    private var activeLine: LyricsLine? {
        guard let activeLineID = player.activeLyricsLineID else { return nil }
        return player.lyricsDocument?.lines.first { $0.id == activeLineID }
    }

    private var firstTimedLine: LyricsLine? {
        player.lyricsDocument?.lines.first
    }

    private var lyricIdentity: String {
        let trackID = player.currentTrack?.localID.uuidString ?? "empty"
        return "\(trackID):\(activeLine?.id ?? player.lyricsState.identity)"
    }

    private var primaryText: String {
        guard let track = player.currentTrack else {
            return "播放歌曲后显示桌面歌词"
        }
        switch player.lyricsState {
        case .idle:
            return track.name
        case .loading:
            return "正在载入歌词…"
        case .loaded:
            if let activeLine {
                return activeLine.original
            }
            if let firstTimedLine {
                return firstTimedLine.original
            }
            if let plainText = player.lyricsDocument?.plainText {
                return plainText.firstNonemptyLine ?? track.name
            }
            return track.name
        case .unavailable:
            return "暂无歌词"
        case .error:
            return "歌词加载失败"
        }
    }

    private var secondaryText: String? {
        if let translation = activeLine?.translated, !translation.isEmpty {
            return translation
        }
        guard let track = player.currentTrack else {
            return "可在设置中随时关闭"
        }
        switch player.lyricsState {
        case .loading:
            return track.name
        case .error(let message):
            return message
        default:
            return track.artistName.isEmpty ? nil : track.artistName
        }
    }

    private var isPlaceholder: Bool {
        player.currentTrack == nil || activeLine == nil
    }
}

private struct DesktopLyricsText: View {
    let identity: String
    let primary: String
    let secondary: String?
    let isPlaceholder: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(primary)
                .font(.title3.weight(.semibold))
                .foregroundStyle(isPlaceholder ? .secondary : .primary)
                .lineLimit(2)
                .contentTransition(.opacity)

            if let secondary, !secondary.isEmpty {
                Text(secondary)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
        }
        .id(identity)
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.24), value: identity)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        if let secondary, !secondary.isEmpty {
            return "\(primary)，\(secondary)"
        }
        return primary
    }
}

private struct DesktopLyricsBackground: View {
    let theme: AppTheme

    var body: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(theme == .northern ? AppTheme.Palette.charcoal.opacity(0.84) : .clear)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(theme.tint.opacity(0.32), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
    }
}

private extension LyricsState {
    var identity: String {
        switch self {
        case .idle: "idle"
        case .loading: "loading"
        case .loaded: "loaded"
        case .unavailable: "unavailable"
        case .error(let message): "error:\(message)"
        }
    }
}

private extension String {
    var firstNonemptyLine: String? {
        split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}
#endif
