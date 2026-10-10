import SwiftUI
import WidgetKit
import UIKit

struct ElkRecentlyPlayedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ElkWidgetKind.recent, provider: ElkHomeWidgetProvider()) { entry in
            ElkRecentWidgetView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("最近播放")
        .description("继续听最近喜欢的音乐，点播放开始聆听。")
        .supportedFamilies(ElkHomeWidgetFamilies.recent)
    }
}

struct ElkRecommendationsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ElkWidgetKind.recommendations, provider: ElkHomeWidgetProvider()) { entry in
            ElkRecommendationsWidgetView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("为你推荐")
        .description("来自 Miulu 主页的精选歌单与音乐。")
        .supportedFamilies(ElkHomeWidgetFamilies.expanded)
    }
}

struct ElkLyricsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ElkWidgetKind.lyrics, provider: ElkHomeWidgetProvider()) { entry in
            ElkLyricsWidgetView(lyrics: entry.snapshot.lyrics)
        }
        .configurationDisplayName("实时歌词")
        .description("当前句与下一句随音乐向上滚动，暂停时停留在正在听的歌词。")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private enum ElkHomeWidgetFamilies {
    static var recent: [WidgetFamily] { [.systemSmall] + expanded }
    static var expanded: [WidgetFamily] {
        if #available(iOS 27.0, *) {
            return [.systemMedium, .systemLarge, .systemExtraLarge, .systemExtraLargePortrait]
        }
        return [.systemMedium, .systemLarge, .systemExtraLarge]
    }
}

nonisolated private struct ElkHomeWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: ElkWidgetSnapshot
}

nonisolated private struct ElkHomeWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> ElkHomeWidgetEntry {
        ElkHomeWidgetEntry(date: .now, snapshot: ElkWidgetSnapshot())
    }

    func getSnapshot(in context: Context, completion: @escaping (ElkHomeWidgetEntry) -> Void) {
        completion(ElkHomeWidgetEntry(date: .now, snapshot: ElkWidgetSnapshotStore().read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ElkHomeWidgetEntry>) -> Void) {
        let entry = ElkHomeWidgetEntry(date: .now, snapshot: ElkWidgetSnapshotStore().read())
        // The audio app publishes lyrics at line/transport changes. There are
        // no timers or networking in the extension; WidgetKit animates between
        // the archived views when the app requests a new timeline.
        completion(Timeline(entries: [entry], policy: .never))
    }
}

/// Home Screen brand asset; Live Activities use a separate small asset.
struct ElkWidgetBrand: View {
    var size: CGFloat = 23
    var body: some View {
        Image("ElkWidgetMark")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(.tint)
            .widgetAccentable()
            .accessibilityLabel("Miulu")
    }
}

private struct ElkWidgetHeader: View {
    let title: String
    var body: some View {
        HStack {
            Text(title).font(.headline).foregroundStyle(.tint).widgetAccentable()
            Spacer(minLength: 8)
            ElkWidgetBrand()
        }
    }
}

private struct ElkRecentWidgetView: View {
    let snapshot: ElkWidgetSnapshot
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let first = snapshot.recent.first {
                if family == .systemSmall {
                    small(first)
                } else if family == .systemMedium {
                    hero(first)
                } else if family == .systemExtraLarge {
                    HStack(spacing: 24) {
                        hero(first)
                        VStack(alignment: .leading, spacing: 12) {
                            Text("最近播放").font(.headline).foregroundStyle(.tint).widgetAccentable()
                            rows(snapshot.recent.dropFirst(), limit: 4)
                            Spacer(minLength: 0)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        hero(first)
                            .frame(maxHeight: 130)
                        Divider()
                        Text("最近播放").font(.caption.weight(.semibold)).foregroundStyle(.tint).widgetAccentable()
                        rows(snapshot.recent.dropFirst(), limit: largeRowCount)
                        Spacer(minLength: 0)
                    }
                }
            } else {
                ElkWidgetEmptyState(title: "最近播放", message: "在 Miulu 听一首歌，\n喜欢的音乐会出现在这里。", symbol: "clock")
            }
        }
        .tint(ElkWidgetPalette.accent)
        .containerBackground(for: .widget) { ElkWidgetBackground() }
        .widgetURL(ElkWidgetRoute.open(.recent).url)
    }

    private var largeRowCount: Int {
        if #available(iOS 27.0, *), family == .systemExtraLargePortrait { return 6 }
        return 3
    }

    private func small(_ item: ElkWidgetItem) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top) {
                ElkWidgetArtwork(item: item, size: 58)
                Spacer(minLength: 0)
                ElkWidgetBrand()
            }
            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 0)
            Link(destination: ElkWidgetRoute.play(itemID: item.id).url) {
                ElkWidgetPlayLabel(isCompact: false)
            }
            .accessibilityLabel("播放 \(item.title)，\(item.subtitle)")
        }
    }

    private func hero(_ item: ElkWidgetItem) -> some View {
        HStack(spacing: 16) {
            ElkWidgetArtwork(item: item, size: 116)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top) {
                    Text("最近播放").font(.caption.weight(.semibold)).foregroundStyle(.tint).widgetAccentable()
                    Spacer(minLength: 4)
                    ElkWidgetBrand(size: 21)
                }
                Text(item.title).font(.headline).lineLimit(2)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 3)
                Link(destination: ElkWidgetRoute.play(itemID: item.id).url) {
                    ElkWidgetPlayLabel(isCompact: false)
                }
                .accessibilityLabel("播放 \(item.title)")
            }
        }
    }

    private func rows(_ items: ArraySlice<ElkWidgetItem>, limit: Int) -> some View {
        ForEach(Array(items.prefix(limit))) { item in
            ElkWidgetMusicRow(item: item, artworkSize: 40)
        }
    }
}

private struct ElkRecommendationsWidgetView: View {
    let snapshot: ElkWidgetSnapshot
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if snapshot.recommendations.isEmpty {
                ElkWidgetEmptyState(title: "为你推荐", message: "打开 Miulu 主页，\n发现下一首喜欢的音乐。", symbol: "sparkles")
            } else {
                ElkWidgetHeader(title: "为你推荐")
                if family == .systemExtraLarge {
                    HStack(alignment: .top, spacing: 24) {
                        recommendationColumn(Array(snapshot.recommendations.prefix(4)))
                        recommendationColumn(Array(snapshot.recommendations.dropFirst(4).prefix(4)))
                    }
                } else {
                    recommendationColumn(Array(snapshot.recommendations.prefix(rowCount)))
                }
                if family != .systemMedium { Spacer(minLength: 0) }
            }
        }
        .tint(ElkWidgetPalette.accent)
        .containerBackground(for: .widget) { ElkWidgetBackground() }
        .widgetURL(ElkWidgetRoute.open(.home).url)
    }

    private var rowCount: Int {
        if family == .systemMedium { return 2 }
        if #available(iOS 27.0, *), family == .systemExtraLargePortrait { return 6 }
        return 4
    }

    private func recommendationColumn(_ items: [ElkWidgetItem]) -> some View {
        VStack(spacing: family == .systemMedium ? 8 : 13) {
            ForEach(items) { item in
                ElkWidgetMusicRow(item: item, artworkSize: family == .systemMedium ? 40 : 50)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ElkLyricsWidgetView: View {
    let lyrics: ElkWidgetLyrics?
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Group {
            if let lyrics {
                VStack(alignment: .leading, spacing: family == .systemMedium ? 9 : 14) {
                    ElkRollingWidgetLyrics(lyrics: lyrics, isCompact: family == .systemMedium)
                    HStack(spacing: 9) {
                        ElkWidgetArtwork(item: lyrics.track, size: family == .systemMedium ? 28 : 44)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(lyrics.track.title)
                                .font(family == .systemMedium ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                                .lineLimit(1)
                            if family != .systemMedium {
                                Text(lyrics.track.subtitle).font(.caption).opacity(0.65).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        ElkWidgetBrand(size: 21).tint(foreground.opacity(0.65))
                    }
                }
                .foregroundStyle(foreground)
            } else {
                ElkWidgetEmptyState(title: "实时歌词", message: "在 Miulu 播放音乐，\n当前句与下一句会显示在这里。", symbol: "quote.opening")
                    .tint(ElkWidgetPalette.accent)
            }
        }
        .containerBackground(for: .widget) {
            if let lyrics { ElkWidgetLyricsBackground(item: lyrics.track) }
            else { ElkWidgetBackground() }
        }
        .widgetURL(ElkWidgetRoute.open(.lyrics).url)
    }

    private var foreground: Color { renderingMode == .fullColor ? .white : .primary }
}

/// Stable per-lyric identity lets the preview move into the current position,
/// travelling exactly the outgoing paragraph's laid-out height plus spacing.
/// The viewport/mask stay fixed; no extension-side callback/timer is required.
private struct ElkRollingWidgetLyrics: View {
    let lyrics: ElkWidgetLyrics
    let isCompact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private var current: String { lyrics.frame?.current ?? lyrics.lines.first ?? "暂无歌词" }
    private var next: String { lyrics.frame?.next ?? lyrics.lines.dropFirst().first ?? "" }
    private var animates: Bool { !reduceMotion && !isLuminanceReduced }

    private struct Row: Identifiable {
        let id: String
        let text: String
        let isNext: Bool
    }

    private var rows: [Row] {
        let currentID = lyrics.frame?.lineID ?? "excerpt:0"
        var result = [Row(id: lyrics.track.id + ":" + currentID, text: current, isNext: false)]
        if !next.isEmpty {
            let nextID = lyrics.frame?.nextLineID ?? currentID + ":next"
            result.append(Row(id: lyrics.track.id + ":" + nextID, text: next, isNext: true))
        }
        return result
    }

    private func transition(for row: Row) -> AnyTransition {
        guard animates else { return .identity }
        // A newly revealed preview waits until the surviving lyric has landed.
        // A seek/song change inserts the current lyric without that delay.
        let insertion = Animation.easeOut(duration: ElkWidgetLyricMotion.revealDuration)
            .delay(row.isNext ? ElkWidgetLyricMotion.scrollDuration : 0)
        return .asymmetric(
            insertion: .opacity.animation(insertion),
            removal: .move(edge: .top)
                .animation(.easeInOut(duration: ElkWidgetLyricMotion.scrollDuration))
        )
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    Text(row.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Include the gap in the row's removal distance. SwiftUI
                        // measures actual wrapping, including mixed-script text.
                        .padding(.bottom, isCompact ? 8 : 20)
                        .transition(transition(for: row))
                }
            }
            // Both lyric paragraphs have identical typography and color. Their
            // hierarchy comes solely from the viewport's vertical fade.
            .font(.system(size: isCompact ? 21 : min(38, geometry.size.width / 8.3), weight: .bold))
            .lineSpacing(isCompact ? 2 : 4)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .animation(animates ? .easeInOut(duration: ElkWidgetLyricMotion.scrollDuration) : nil,
                       value: rows.map(\.id))
        }
        .clipped()
        .mask(alignment: .bottom) {
            LinearGradient(stops: [.init(color: .black, location: 0),
                                   .init(color: .black, location: 0.25),
                                   .init(color: .black.opacity(0.7), location: 0.5),
                                   .init(color: .black.opacity(0.3), location: 0.75),
                                   .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([current, next].filter { !$0.isEmpty }.joined(separator: "，"))
    }
}

private struct ElkWidgetMusicRow: View {
    let item: ElkWidgetItem
    let artworkSize: CGFloat
    var body: some View {
        HStack(spacing: 10) {
            ElkWidgetArtwork(item: item, size: artworkSize)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Link(destination: ElkWidgetRoute.play(itemID: item.id).url) {
                ElkWidgetPlayLabel(isCompact: true)
            }
            .accessibilityLabel("播放 \(item.title)，\(item.subtitle)")
        }
    }
}

private struct ElkWidgetPlayLabel: View {
    let isCompact: Bool
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "play.fill").font(.system(size: isCompact ? 12 : 13, weight: .semibold))
            if !isCompact { Text("播放").font(.subheadline.weight(.semibold)) }
        }
        .frame(width: isCompact ? 32 : nil, height: 32)
        .padding(.horizontal, isCompact ? 0 : 14)
        .background(.primary.opacity(0.1), in: Capsule())
        .foregroundStyle(.primary)
    }
}

private struct ElkWidgetArtwork: View {
    let item: ElkWidgetItem
    let size: CGFloat
    var body: some View {
        Group {
            if let image = ElkWidgetImages.image(fileName: item.artworkFileName) {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.desaturated)
                    .scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.tint.opacity(0.12))
                    Image("ElkWidgetMark").resizable().scaledToFit()
                        .frame(width: size * 0.5, height: size * 0.5)
                        .foregroundStyle(.tint.opacity(0.7))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size > 70 ? 10 : 6))
        .accessibilityHidden(true)
    }
}

private struct ElkWidgetEmptyState: View {
    let title: String
    let message: String
    let symbol: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ElkWidgetHeader(title: title)
            Spacer(minLength: 0)
            Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
            Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private enum ElkWidgetPalette {
    static let accent = Color(red: 0.32, green: 0.62, blue: 0.58)
}

private struct ElkWidgetBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(uiColor: .secondarySystemBackground), Color(uiColor: .systemBackground)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct ElkWidgetLyricsBackground: View {
    let item: ElkWidgetItem
    @Environment(\.widgetRenderingMode) private var renderingMode
    var body: some View {
        if renderingMode == .fullColor {
            ZStack {
                Color(red: 0.13, green: 0.24, blue: 0.27)
                if let image = ElkWidgetImages.image(fileName: item.artworkFileName) {
                    GeometryReader { geometry in
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped().opacity(0.14)
                    }
                }
                LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.75)],
                               startPoint: .top, endPoint: .bottom)
            }
        } else { Color.clear }
    }
}

private enum ElkWidgetImages {
    static func image(fileName: String?) -> UIImage? {
        guard let url = ElkWidgetSnapshotStore().artworkURL(fileName: fileName) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
}

#Preview("最近播放 · 小", as: .systemSmall) {
    ElkRecentlyPlayedWidget()
} timeline: {
    ElkHomeWidgetEntry(date: .now, snapshot: ElkWidgetSnapshot())
}

#Preview("推荐 · 中", as: .systemMedium) {
    ElkRecommendationsWidget()
} timeline: {
    ElkHomeWidgetEntry(date: .now, snapshot: ElkWidgetSnapshot())
}

#Preview("歌词 · 大", as: .systemLarge) {
    ElkLyricsWidget()
} timeline: {
    ElkHomeWidgetEntry(date: .now, snapshot: ElkWidgetSnapshot())
}
