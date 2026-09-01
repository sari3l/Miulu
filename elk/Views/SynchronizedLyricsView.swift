import SwiftUI

enum LyricsPresentation {
    case inspector
    case nowPlaying

    var lineSpacing: CGFloat {
        switch self {
        case .inspector: 18
        case .nowPlaying: 52
        }
    }

    var originalFont: Font {
        switch self {
        case .inspector: .title3
        case .nowPlaying: .system(size: 30)
        }
    }

    var translatedFont: Font {
        switch self {
        case .inspector: .subheadline
        case .nowPlaying: .title3
        }
    }

    var plainOriginalFont: Font {
        switch self {
        case .inspector: .title3.weight(.medium)
        case .nowPlaying: .system(size: 30, weight: .semibold)
        }
    }

    var plainTranslatedFont: Font {
        switch self {
        case .inspector: .body
        case .nowPlaying: .title3
        }
    }
}

struct SynchronizedLyricsView: View {
    @Environment(PlayerController.self) private var player
    let presentation: LyricsPresentation

    init(presentation: LyricsPresentation = .inspector) {
        self.presentation = presentation
    }

    var body: some View {
        Group {
            switch player.lyricsState {
            case .idle:
                LyricsStatusView(
                    systemName: "quote.bubble",
                    title: "播放歌曲后在这里查看歌词"
                )
            case .loading:
                LyricsLoadingView()
            case .loaded:
                if let document = player.lyricsDocument {
                    LyricsDocumentView(
                        document: document,
                        activeLineID: player.activeLyricsLineID,
                        presentation: presentation
                    )
                } else {
                    LyricsStatusView(
                        systemName: "quote.bubble",
                        title: "暂无歌词"
                    )
                }
            case .unavailable:
                LyricsStatusView(
                    systemName: "quote.bubble",
                    title: "暂无歌词",
                    message: "这首歌曲暂时没有可用歌词"
                )
            case .error(let message):
                LyricsStatusView(
                    systemName: "exclamationmark.triangle",
                    title: "歌词加载失败",
                    message: message
                )
            }
        }
        .id(player.currentTrack?.localID)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LyricsDocumentView: View {
    let document: LyricsDocument
    let activeLineID: LyricsLine.ID?
    let presentation: LyricsPresentation

    var body: some View {
        if !document.lines.isEmpty {
            TimedLyricsView(
                lines: document.lines,
                activeLineID: activeLineID,
                presentation: presentation
            )
        } else if let plainText = document.plainText, !plainText.isEmpty {
            PlainLyricsView(
                original: plainText,
                translated: document.translatedPlainText,
                presentation: presentation
            )
        } else {
            LyricsStatusView(
                systemName: "quote.bubble",
                title: "暂无歌词",
                message: "这首歌曲暂时没有可用歌词"
            )
        }
    }
}

private struct TimedLyricsView: View {
    @State private var nowPlayingScrollTargetID: LyricsLine.ID?

    let lines: [LyricsLine]
    let activeLineID: LyricsLine.ID?
    let presentation: LyricsPresentation

    var body: some View {
        let activeIndex = activeLineID.flatMap { activeID in
            lines.firstIndex { $0.id == activeID }
        }

        GeometryReader { geometry in
            switch presentation {
            case .inspector:
                inspectorLyrics(in: geometry, activeIndex: activeIndex)
            case .nowPlaying:
                nowPlayingLyrics(
                    in: geometry,
                    activeIndex: activeIndex ?? lines.indices.first
                )
            }
        }
    }

    private func nowPlayingLyrics(
        in geometry: GeometryProxy,
        activeIndex: Int?
    ) -> some View {
        let lineSpacing = max(
            presentation.lineSpacing,
            min(96, geometry.size.height / 6.4 - 30)
        )

        return ScrollView(.vertical, showsIndicators: false) {
            lyricsStack(
                activeIndex: activeIndex,
                spacing: lineSpacing,
                nowPlayingViewportHeight: geometry.size.height
            )
                .scrollTargetLayout()
                .padding(.horizontal, 24)
                .padding(.top, max(84, geometry.size.height * 0.30))
                .padding(.bottom, max(32, geometry.size.height * 0.70))
        }
        .scrollPosition(
            id: $nowPlayingScrollTargetID,
            anchor: LyricsScrollBehavior.nowPlayingAnchor
        )
        .onAppear {
            nowPlayingScrollTargetID = activeLineID
        }
        .onChange(of: activeLineID) { oldID, newID in
            guard newID != oldID, let newID else { return }
            withAnimation(LyricsScrollBehavior.nowPlayingScrollAnimation) {
                nowPlayingScrollTargetID = newID
            }
        }
    }

    private func inspectorLyrics(
        in geometry: GeometryProxy,
        activeIndex: Int?
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: presentation.lineSpacing) {
                    Color.clear
                        .frame(height: 6)
                        .id(LyricsScrollMarker.top)
                        .accessibilityHidden(true)

                    lyricsRows(activeIndex: activeIndex)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, max(32, geometry.size.height * 0.64))
            }
            .onAppear {
                scrollInspector(to: activeLineID, using: proxy, animated: false)
            }
            .onChange(of: activeLineID) { oldID, newID in
                guard newID != oldID else { return }
                scrollInspector(to: newID, using: proxy, animated: true)
            }
        }
    }

    private func scrollInspector(
        to lineID: LyricsLine.ID?,
        using proxy: ScrollViewProxy,
        animated: Bool
    ) {
        let scroll = {
            if let lineID,
                let activeIndex = lines.firstIndex(where: { $0.id == lineID }),
               activeIndex >= LyricsScrollBehavior.leadingVisibleLineCount {
                proxy.scrollTo(lineID, anchor: LyricsScrollBehavior.inspectorAnchor)
            } else {
                proxy.scrollTo(LyricsScrollMarker.top, anchor: .top)
            }
        }

        if animated {
            withAnimation(
                .smooth(duration: 0.82, extraBounce: 0)
                    .delay(0.06),
                scroll
            )
        } else {
            scroll()
        }
    }

    private func lyricsStack(
        activeIndex: Int?,
        spacing: CGFloat,
        nowPlayingViewportHeight: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            lyricsRows(
                activeIndex: activeIndex,
                nowPlayingViewportHeight: nowPlayingViewportHeight
            )
        }
    }

    private func lyricsRows(
        activeIndex: Int?,
        nowPlayingViewportHeight: CGFloat? = nil
    ) -> some View {
        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
            TimedLyricsLineButton(
                line: line,
                isActive: line.id == activeLineID,
                distanceFromActive: activeIndex.map { abs(index - $0) },
                presentation: presentation,
                nowPlayingViewportHeight: nowPlayingViewportHeight
            )
            .id(line.id)
        }
    }
}

private enum LyricsScrollMarker: Hashable {
    case top
}

private enum LyricsScrollBehavior {
    static let leadingVisibleLineCount = 4
    static let inspectorAnchor = UnitPoint(x: 0.5, y: 0.36)
    static let nowPlayingAnchor = UnitPoint(x: 0.5, y: 0.30)
    static let nowPlayingScrollAnimation = Animation.smooth(
        duration: 0.82,
        extraBounce: 0
    ).delay(0.06)
    static let nowPlayingEmphasisAnimation = Animation.smooth(
        duration: 0.72,
        extraBounce: 0
    )
}

private struct TimedLyricsLineButton: View {
    @Environment(PlayerController.self) private var player
    @State private var isHovering = false

    let line: LyricsLine
    let isActive: Bool
    let distanceFromActive: Int?
    let presentation: LyricsPresentation
    let nowPlayingViewportHeight: CGFloat?

    var body: some View {
        Button {
            player.seek(TimeInterval(line.startTimeMilliseconds) / 1_000)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(line.original)
                    .font(presentation.originalFont)
                    .fontWeight(originalFontWeight)
                    .fixedSize(horizontal: false, vertical: true)
                if let translation = line.translated, !translation.isEmpty {
                    Text(translation)
                        .font(presentation.translatedFont)
                        .fontWeight(translatedFontWeight)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive || isHoverHighlighted ? .primary : .secondary)
        .modifier(
            LyricsVisualFocusModifier(
                presentation: presentation,
                fallbackBlurRadius: blurRadius,
                fallbackOpacity: visualOpacity,
                nowPlayingViewportHeight: nowPlayingViewportHeight,
                isHoverHighlighted: isHoverHighlighted
            )
        )
        .scaleEffect(
            isActive ? activeScale : (isHoverHighlighted ? 1.015 : 1),
            anchor: .leading
        )
        .zIndex(isActive ? 1 : 0)
        .animation(
            distanceAnimation,
            value: distanceFromActive
        )
        .animation(
            .smooth(duration: 0.18, extraBounce: 0),
            value: isHovering
        )
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isActive ? "当前歌词" : "")
        .accessibilityHint("跳转到这句歌词")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var clampedDistance: CGFloat {
        CGFloat(min(distanceFromActive ?? 1, 8))
    }

    private var isHoverHighlighted: Bool {
        isHovering && !isActive
    }

    private var originalFontWeight: Font.Weight {
        switch presentation {
        case .inspector:
            isActive ? .bold : .regular
        case .nowPlaying:
            .semibold
        }
    }

    private var translatedFontWeight: Font.Weight {
        switch presentation {
        case .inspector:
            isActive ? .semibold : .regular
        case .nowPlaying:
            .medium
        }
    }

    private var blurRadius: CGFloat {
        guard !isActive, !isHoverHighlighted else { return 0 }
        switch presentation {
        case .inspector:
            return min(0.7, 0.08 + max(0, clampedDistance - 1) * 0.09)
        case .nowPlaying:
            return min(5.5, 0.80 + clampedDistance * 0.85)
        }
    }

    private var visualOpacity: Double {
        guard !isActive else { return 1 }
        if isHoverHighlighted { return 0.96 }
        switch presentation {
        case .inspector:
            return max(0.72, 0.92 - Double(clampedDistance) * 0.025)
        case .nowPlaying:
            return max(0.44, 0.88 - Double(clampedDistance) * 0.065)
        }
    }

    private var activeScale: CGFloat {
        switch presentation {
        case .inspector: 1.14
        case .nowPlaying: 1
        }
    }

    private var distanceAnimation: Animation {
        switch presentation {
        case .inspector:
            .smooth(duration: 0.42, extraBounce: 0)
        case .nowPlaying:
            LyricsScrollBehavior.nowPlayingEmphasisAnimation
        }
    }

    private var accessibilityLabel: String {
        if let translation = line.translated, !translation.isEmpty {
            return "\(line.original)，\(translation)"
        }
        return line.original
    }
}

private struct LyricsVisualFocusModifier: ViewModifier {
    let presentation: LyricsPresentation
    let fallbackBlurRadius: CGFloat
    let fallbackOpacity: Double
    let nowPlayingViewportHeight: CGFloat?
    let isHoverHighlighted: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        switch presentation {
        case .inspector:
            content
                .opacity(fallbackOpacity)
                .blur(radius: fallbackBlurRadius)
        case .nowPlaying:
            content.visualEffect { effect, geometry in
                let lineFrame = geometry.frame(in: .scrollView(axis: .vertical))
                let viewportHeight = nowPlayingViewportHeight ?? 0
                let focusY = viewportHeight * 0.30
                let distanceFromFocus = max(0, abs(lineFrame.midY - focusY) - 28)
                let baseBlur = min(9.5, distanceFromFocus / 70 * 3)
                let blur = isHoverHighlighted ? 0 : baseBlur
                let baseOpacity = max(0.38, 1 - Double(distanceFromFocus / 430))
                let opacity = isHoverHighlighted ? 1 : baseOpacity

                return effect
                    .opacity(opacity)
                    .blur(radius: blur)
            }
        }
    }
}

private struct PlainLyricsView: View {
    let original: String
    let translated: String?
    let presentation: LyricsPresentation

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text(original)
                    .font(presentation.plainOriginalFont)
                if let translated, !translated.isEmpty {
                    Text(translated)
                        .font(presentation.plainTranslatedFont)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }
}

private struct LyricsLoadingView: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("正在载入歌词…")
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}

private struct LyricsStatusView: View {
    let systemName: String
    let title: String
    var message: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemName)
                .font(.title2)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            if let message, !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(.secondary)
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}
