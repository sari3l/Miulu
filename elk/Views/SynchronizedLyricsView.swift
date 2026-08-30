import SwiftUI

struct SynchronizedLyricsView: View {
    @Environment(PlayerController.self) private var player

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
                        activeLineID: player.activeLyricsLineID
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

    var body: some View {
        if !document.lines.isEmpty {
            TimedLyricsView(
                lines: document.lines,
                activeLineID: activeLineID
            )
        } else if let plainText = document.plainText, !plainText.isEmpty {
            PlainLyricsView(
                original: plainText,
                translated: document.translatedPlainText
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
    let lines: [LyricsLine]
    let activeLineID: LyricsLine.ID?
    @State private var centeredLineID: LyricsLine.ID?

    var body: some View {
        let activeIndex = activeLineID.flatMap { activeID in
            lines.firstIndex { $0.id == activeID }
        }

        GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        TimedLyricsLineButton(
                            line: line,
                            isActive: line.id == activeLineID,
                            distanceFromActive: activeIndex.map { abs(index - $0) }
                        )
                        .id(line.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 24)
                .padding(.top, max(84, geometry.size.height * 0.34))
                .padding(.bottom, max(32, geometry.size.height * 0.64))
            }
            .scrollPosition(
                id: $centeredLineID,
                anchor: UnitPoint(x: 0.5, y: 0.36)
            )
            .onAppear {
                centeredLineID = activeLineID
            }
            .onChange(of: activeLineID) { oldID, newID in
                guard newID != oldID, let newID else { return }
                withAnimation(
                    .smooth(duration: 0.82, extraBounce: 0)
                        .delay(0.06)
                ) {
                    centeredLineID = newID
                }
            }
        }
    }
}

private struct TimedLyricsLineButton: View {
    @Environment(PlayerController.self) private var player
    @State private var isHovering = false

    let line: LyricsLine
    let isActive: Bool
    let distanceFromActive: Int?

    var body: some View {
        Button {
            player.seek(TimeInterval(line.startTimeMilliseconds) / 1_000)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(line.original)
                    .font(.title3)
                    .fontWeight(isActive ? .bold : .regular)
                if let translation = line.translated, !translation.isEmpty {
                    Text(translation)
                        .font(.subheadline)
                        .fontWeight(isActive ? .semibold : .regular)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive || isHoverHighlighted ? .primary : .secondary)
        .opacity(visualOpacity)
        .blur(radius: blurRadius)
        .scaleEffect(isActive ? 1.14 : (isHoverHighlighted ? 1.015 : 1), anchor: .leading)
        .zIndex(isActive ? 1 : 0)
        .animation(
            .smooth(duration: 0.42, extraBounce: 0),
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

    private var blurRadius: CGFloat {
        guard !isActive, !isHoverHighlighted else { return 0 }
        return min(0.7, 0.08 + max(0, clampedDistance - 1) * 0.09)
    }

    private var visualOpacity: Double {
        guard !isActive else { return 1 }
        if isHoverHighlighted { return 0.96 }
        return max(0.72, 0.92 - Double(clampedDistance) * 0.025)
    }

    private var accessibilityLabel: String {
        if let translation = line.translated, !translation.isEmpty {
            return "\(line.original)，\(translation)"
        }
        return line.original
    }
}

private struct PlainLyricsView: View {
    let original: String
    let translated: String?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text(original)
                    .font(.title3.weight(.medium))
                if let translated, !translated.isEmpty {
                    Text(translated)
                        .font(.body)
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
