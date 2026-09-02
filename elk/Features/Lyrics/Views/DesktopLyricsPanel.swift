#if os(macOS)
import AppKit
import SwiftUI

enum DesktopLyricsPreference {
    static let storageKey = "elk.desktopLyrics.enabled.v1"
    static let lineModeStorageKey = "elk.desktopLyrics.lineMode.v1"
    static let twoLineAlignmentStorageKey = "elk.desktopLyrics.twoLineAlignment.v1"
    static let backgroundOpacityStorageKey = "elk.desktopLyrics.backgroundOpacity.v1"
    static let horizontalPositionStorageKey = "elk.desktopLyrics.position.x.v1"
    static let verticalPositionStorageKey = "elk.desktopLyrics.position.y.v1"

    static let defaultBackgroundOpacity = 0.62
    static let backgroundOpacityRange = 0.0...0.85

    static func clampedBackgroundOpacity(_ opacity: Double) -> Double {
        guard opacity.isFinite else { return defaultBackgroundOpacity }
        return min(max(opacity, backgroundOpacityRange.lowerBound), backgroundOpacityRange.upperBound)
    }
}

enum DesktopLyricsLineMode: String, CaseIterable, Identifiable, Sendable {
    case single
    case twoLines

    var id: Self { self }

    var label: String {
        switch self {
        case .single: "单行"
        case .twoLines: "双行"
        }
    }
}

enum DesktopLyricsTwoLineAlignment: String, CaseIterable, Identifiable, Sendable {
    case split
    case leading
    case center
    case trailing

    var id: Self { self }

    var label: String {
        switch self {
        case .split: "两侧对齐"
        case .leading: "左对齐"
        case .center: "居中"
        case .trailing: "右对齐"
        }
    }
}

private enum DesktopLyricsPanelMetrics {
    static let cornerRadius: CGFloat = 16
    static let minimumWidth: CGFloat = 250
    static let maximumWidth: CGFloat = 720
    static let safeScreenMargin: CGFloat = 18
    static let centerSnapDistance: CGFloat = 8
    static let defaultHorizontalPosition = 0.5
    static let defaultVerticalPosition = 0.88
}

@MainActor
final class DesktopLyricsPanelController: NSObject {
    private let player: PlayerController
    private var panel: DesktopLyricsPanel?
    private var screenParametersObserver: NSObjectProtocol?
    private var activeSpaceObserver: NSObjectProtocol?
    private var displayIdentifier: NSNumber?

    init(player: PlayerController) {
        self.player = player
        super.init()
    }

    deinit {
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
        }
        if let activeSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activeSpaceObserver)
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
        updatePanelFrame(panel)
        panel.startMousePassthroughMonitoring()
        panel.orderFrontRegardless()
    }

    private func hide() {
        panel?.stopMousePassthroughMonitoring()
        panel?.orderOut(nil)
    }

    private func makePanel() -> DesktopLyricsPanel {
        let targetScreen = NSScreen.main ?? NSScreen.screens.first
        displayIdentifier = targetScreen?.desktopLyricsDisplayIdentifier
        let initialFrame = targetScreen?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1, height: 1)
        let panel = DesktopLyricsPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .fullScreenAuxiliary,
            .fullScreenDisallowsTiling,
        ]
        panel.animationBehavior = .utilityWindow

        let rootView = DesktopLyricsPanelView(
            onInteractiveRegionChange: { [weak panel] interactiveRegion in
                panel?.interactiveRegion = interactiveRegion
            },
            onDraggingChange: { [weak panel] isDragging in
                panel?.isDraggingLyrics = isDragging
            }
        )
            .environment(player)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView

        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                self.updatePanelFrame(panel)
            }
        }
        activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                self.updatePanelFrame(panel)
                if panel.isVisible {
                    panel.orderFrontRegardless()
                }
            }
        }

        self.panel = panel
        return panel
    }

    private func updatePanelFrame(_ panel: DesktopLyricsPanel) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let targetScreen = screens.first {
            $0.desktopLyricsDisplayIdentifier == displayIdentifier
        }
            ?? panel.screen
            ?? NSScreen.main
            ?? screens[0]
        displayIdentifier = targetScreen.desktopLyricsDisplayIdentifier
        if panel.frame != targetScreen.visibleFrame {
            panel.setFrame(targetScreen.visibleFrame, display: false)
        }
        panel.refreshMousePassthrough()
    }
}

private final class DesktopLyricsPanel: NSPanel {
    var interactiveRegion: CGRect? {
        didSet { refreshMousePassthrough() }
    }

    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    var isDraggingLyrics = false {
        didSet {
            guard isDraggingLyrics != oldValue else { return }
            refreshMousePassthrough()
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    deinit {
        stopMousePassthroughMonitoring()
    }

    func startMousePassthroughMonitoring() {
        guard localMouseMonitor == nil, globalMouseMonitor == nil else { return }
        let eventMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseUp]
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) {
            [weak self] event in
            MainActor.assumeIsolated {
                self?.refreshMousePassthrough()
            }
            return event
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshMousePassthrough()
            }
        }
        refreshMousePassthrough()
    }

    func stopMousePassthroughMonitoring() {
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        isDraggingLyrics = false
        ignoresMouseEvents = true
    }

    func refreshMousePassthrough() {
        let isContinuingCapturedDrag = !ignoresMouseEvents
            && NSEvent.pressedMouseButtons & 1 != 0
        if isDraggingLyrics || isContinuingCapturedDrag {
            ignoresMouseEvents = false
            return
        }
        guard let interactiveRegion, !interactiveRegion.isEmpty else {
            ignoresMouseEvents = true
            return
        }
        let pointInWindow = convertPoint(fromScreen: NSEvent.mouseLocation)
        let pointInSwiftUICoordinates = NSPoint(
            x: pointInWindow.x,
            y: frame.height - pointInWindow.y
        )
        let hitPath = NSBezierPath(
            roundedRect: interactiveRegion,
            xRadius: DesktopLyricsPanelMetrics.cornerRadius,
            yRadius: DesktopLyricsPanelMetrics.cornerRadius
        )
        let shouldIgnoreMouseEvents = !hitPath.contains(pointInSwiftUICoordinates)
        if ignoresMouseEvents != shouldIgnoreMouseEvents {
            ignoresMouseEvents = shouldIgnoreMouseEvents
        }
    }
}

private extension NSScreen {
    var desktopLyricsDisplayIdentifier: NSNumber? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    }
}

private struct DesktopLyricsPanelView: View {
    @Environment(PlayerController.self) private var player
    @AppStorage(DesktopLyricsPreference.lineModeStorageKey)
    private var lineMode: DesktopLyricsLineMode = .single
    @AppStorage(DesktopLyricsPreference.twoLineAlignmentStorageKey)
    private var twoLineAlignment: DesktopLyricsTwoLineAlignment = .split
    @AppStorage(DesktopLyricsPreference.backgroundOpacityStorageKey)
    private var backgroundOpacity = DesktopLyricsPreference.defaultBackgroundOpacity
    @AppStorage(DesktopLyricsPreference.horizontalPositionStorageKey)
    private var horizontalPosition = DesktopLyricsPanelMetrics.defaultHorizontalPosition
    @AppStorage(DesktopLyricsPreference.verticalPositionStorageKey)
    private var verticalPosition = DesktopLyricsPanelMetrics.defaultVerticalPosition
    @GestureState private var dragTranslation: CGSize = .zero
    @GestureState private var isDragging = false
    @State private var lyricSurfaceSize = CGSize(
        width: DesktopLyricsPanelMetrics.minimumWidth,
        height: 80
    )

    let onInteractiveRegionChange: @MainActor (CGRect?) -> Void
    let onDraggingChange: @MainActor (Bool) -> Void

    var body: some View {
        GeometryReader { geometry in
            lyricSurface(maximumWidth: maximumSurfaceWidth(in: geometry.size))
                .onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { newSize in
                    if lyricSurfaceSize != newSize {
                        lyricSurfaceSize = newSize
                    }
                }
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { interactiveRegion in
                    onInteractiveRegionChange(interactiveRegion)
                }
                .position(displayedPosition(in: geometry.size))
                .gesture(dragGesture(in: geometry.size))
                .animation(.easeInOut(duration: 0.28), value: lyricIdentity)
        }
        .onDisappear {
            onInteractiveRegionChange(nil)
            onDraggingChange(false)
        }
        .onChange(of: isDragging, initial: true) { _, isDragging in
            onDraggingChange(isDragging)
        }
    }

    private func lyricSurface(maximumWidth: CGFloat) -> some View {
        DesktopLyricsCapsuleLayout(
            minimumWidth: min(DesktopLyricsPanelMetrics.minimumWidth, maximumWidth),
            maximumWidth: maximumWidth
        ) {
            DesktopLyricsText(
                identity: lyricIdentity,
                primary: primaryText,
                secondary: secondaryText,
                isPlaceholder: isPlaceholder,
                lineMode: lineMode,
                twoLineAlignment: twoLineAlignment
            )
            .padding(.horizontal, 26)
            .padding(.vertical, 11)
        }
        .fixedSize()
        .background {
            DesktopLyricsBackground(
                opacity: DesktopLyricsPreference.clampedBackgroundOpacity(backgroundOpacity)
            )
        }
        .contentShape(
            RoundedRectangle(
                cornerRadius: DesktopLyricsPanelMetrics.cornerRadius,
                style: .continuous
            )
        )
    }

    private func maximumSurfaceWidth(in containerSize: CGSize) -> CGFloat {
        max(
            1,
            min(
                DesktopLyricsPanelMetrics.maximumWidth,
                containerSize.width - DesktopLyricsPanelMetrics.safeScreenMargin * 2
            )
        )
    }

    private func dragGesture(in containerSize: CGSize) -> some Gesture {
        DragGesture(coordinateSpace: .global)
            .updating($dragTranslation) { value, state, _ in
                state = value.translation
            }
            .updating($isDragging) { _, state, _ in
                state = true
            }
            .onEnded { value in
                var destination = constrainedPosition(
                    CGPoint(
                        x: storedPosition(in: containerSize).x + value.translation.width,
                        y: storedPosition(in: containerSize).y + value.translation.height
                    ),
                    in: containerSize
                )
                let center = CGPoint(x: containerSize.width / 2, y: containerSize.height / 2)
                if abs(destination.x - center.x) <= DesktopLyricsPanelMetrics.centerSnapDistance {
                    destination.x = center.x
                }
                if abs(destination.y - center.y) <= DesktopLyricsPanelMetrics.centerSnapDistance {
                    destination.y = center.y
                }
                guard containerSize.width > 0, containerSize.height > 0 else { return }
                horizontalPosition = Double(destination.x / containerSize.width)
                verticalPosition = Double(destination.y / containerSize.height)
            }
    }

    private func displayedPosition(in containerSize: CGSize) -> CGPoint {
        let storedPosition = storedPosition(in: containerSize)
        return constrainedPosition(
            CGPoint(
                x: storedPosition.x + dragTranslation.width,
                y: storedPosition.y + dragTranslation.height
            ),
            in: containerSize
        )
    }

    private func storedPosition(in containerSize: CGSize) -> CGPoint {
        let horizontalFactor = horizontalPosition.isFinite
            ? horizontalPosition
            : DesktopLyricsPanelMetrics.defaultHorizontalPosition
        let verticalFactor = verticalPosition.isFinite
            ? verticalPosition
            : DesktopLyricsPanelMetrics.defaultVerticalPosition
        return constrainedPosition(
            CGPoint(
                x: containerSize.width * CGFloat(horizontalFactor),
                y: containerSize.height * CGFloat(verticalFactor)
            ),
            in: containerSize
        )
    }

    private func constrainedPosition(
        _ proposedPosition: CGPoint,
        in containerSize: CGSize
    ) -> CGPoint {
        let horizontalInset = min(
            containerSize.width / 2,
            lyricSurfaceSize.width / 2 + DesktopLyricsPanelMetrics.safeScreenMargin
        )
        let verticalInset = min(
            containerSize.height / 2,
            lyricSurfaceSize.height / 2 + DesktopLyricsPanelMetrics.safeScreenMargin
        )
        return CGPoint(
            x: min(
                max(proposedPosition.x, horizontalInset),
                max(horizontalInset, containerSize.width - horizontalInset)
            ),
            y: min(
                max(proposedPosition.y, verticalInset),
                max(verticalInset, containerSize.height - verticalInset)
            )
        )
    }

    private var activeLine: LyricsLine? {
        guard let activeLineID = player.activeLyricsLineID else { return nil }
        return player.lyricsDocument?.lines.first { $0.id == activeLineID }
    }

    private var firstTimedLine: LyricsLine? {
        player.lyricsDocument?.lines.first
    }

    private var displayedLine: LyricsLine? {
        activeLine ?? firstTimedLine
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
            if let displayedLine {
                return displayedLine.original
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
        guard lineMode == .twoLines, player.currentTrack != nil else { return nil }

        switch player.lyricsState {
        case .loaded:
            guard let document = player.lyricsDocument else { return nil }
            if document.lines.isEmpty {
                return document.translatedPlainText?.firstNonemptyLine
                    ?? document.plainText?.secondNonemptyLine
            }
            if let translation = displayedLine?.translated?.trimmedNonempty {
                return translation
            }
            return nextTimedLine?.original.trimmedNonempty
        case .error(let message):
            return message.trimmedNonempty
        case .idle, .loading, .unavailable:
            return nil
        }
    }

    private var nextTimedLine: LyricsLine? {
        guard let displayedLine,
              let lines = player.lyricsDocument?.lines,
              let currentIndex = lines.firstIndex(where: { $0.id == displayedLine.id })
        else {
            return nil
        }
        let nextIndex = lines.index(after: currentIndex)
        guard nextIndex < lines.endIndex else { return nil }
        return lines[nextIndex]
    }

    private var isPlaceholder: Bool {
        guard player.currentTrack != nil else { return true }
        guard case .loaded = player.lyricsState else { return true }
        return displayedLine == nil
            && player.lyricsDocument?.plainText?.firstNonemptyLine == nil
    }
}

private struct DesktopLyricsCapsuleLayout: Layout {
    let minimumWidth: CGFloat
    let maximumWidth: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let idealSize = subview.sizeThatFits(.unspecified)
        let proposedMaximum = proposal.width ?? maximumWidth
        let availableWidth = min(maximumWidth, proposedMaximum)
        let width = min(max(idealSize.width, minimumWidth), availableWidth)
        let fittedSize = subview.sizeThatFits(
            ProposedViewSize(width: width, height: proposal.height)
        )
        return CGSize(width: width, height: fittedSize.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: CGPoint(x: bounds.midX, y: bounds.midY),
            anchor: .center,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

private struct DesktopLyricsText: View {
    let identity: String
    let primary: String
    let secondary: String?
    let isPlaceholder: Bool
    let lineMode: DesktopLyricsLineMode
    let twoLineAlignment: DesktopLyricsTwoLineAlignment

    var body: some View {
        VStack(spacing: 5) {
            Text(primary)
                .font(.system(.title, design: .rounded, weight: .bold))
                .foregroundStyle(.white.opacity(isPlaceholder ? 0.82 : 1))
                .multilineTextAlignment(primaryTextAlignment)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .allowsTightening(true)
                .frame(maxWidth: .infinity, alignment: primaryFrameAlignment)
                .contentTransition(.opacity)
                .shadow(color: .black.opacity(0.52), radius: 3, y: 1)

            if lineMode == .twoLines {
                Text(secondary ?? " ")
                    .font(.system(.body, design: .rounded, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(secondaryTextAlignment)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity, alignment: secondaryFrameAlignment)
                    .contentTransition(.opacity)
                    .opacity(secondary == nil ? 0 : 1)
                    .shadow(color: .black.opacity(0.46), radius: 2, y: 1)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("desktop-lyrics-\(identity)")
    }

    private var accessibilityLabel: String {
        if let secondary, !secondary.isEmpty {
            return "\(primary)，\(secondary)"
        }
        return primary
    }

    private var primaryFrameAlignment: Alignment {
        guard lineMode == .twoLines else { return .center }
        return switch twoLineAlignment {
        case .split, .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private var secondaryFrameAlignment: Alignment {
        switch twoLineAlignment {
        case .split, .trailing: .trailing
        case .leading: .leading
        case .center: .center
        }
    }

    private var primaryTextAlignment: TextAlignment {
        guard lineMode == .twoLines else { return .center }
        return switch twoLineAlignment {
        case .split, .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private var secondaryTextAlignment: TextAlignment {
        switch twoLineAlignment {
        case .split, .trailing: .trailing
        case .leading: .leading
        case .center: .center
        }
    }
}

private struct DesktopLyricsBackground: View {
    let opacity: Double

    var body: some View {
        RoundedRectangle(
            cornerRadius: DesktopLyricsPanelMetrics.cornerRadius,
            style: .continuous
        )
            .fill(.black.opacity(opacity))
            .overlay {
                RoundedRectangle(
                    cornerRadius: DesktopLyricsPanelMetrics.cornerRadius,
                    style: .continuous
                )
                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.32), radius: 10, y: 4)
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
    var trimmedNonempty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var firstNonemptyLine: String? {
        split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    var secondNonemptyLine: String? {
        split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .dropFirst()
            .first
    }
}
#endif
