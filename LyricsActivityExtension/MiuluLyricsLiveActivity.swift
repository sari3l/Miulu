import ActivityKit
import SwiftUI
import WidgetKit
import ImageIO
import UIKit

struct MiuluLyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            LyricsActivityCard(context: context)
                .tint(.mint)
                .padding(18)
                .activityBackgroundTint(.black.opacity(0.86))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "miulu://now-playing"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        MiuluActivityBrand(size: 18)
                            .tint(.mint)
                        Text("Miulu")
                    }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.mint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(status(context)).font(.caption).foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(context.state.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        LyricsActivityLines(context: context)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
                }
            } compactLeading: {
                MiuluActivityBrand(size: 20)
                    .tint(.mint)
                    .accessibilityLabel(context.state.isPlaying ? "Miulu 歌词" : "已暂停")
            } compactTrailing: {
                LyricsActivityArtwork(fileName: context.state.artworkFileName, size: 24)
                    .accessibilityHidden(false)
                    .accessibilityLabel("专辑封面，\(context.state.title)")
            } minimal: {
                MiuluActivityBrand(size: 20).tint(.mint)
                    .accessibilityLabel("Miulu 歌词")
            }
            .keylineTint(.mint)
            .widgetURL(URL(string: "miulu://now-playing"))
        }
    }

    private func status(_ context: ActivityViewContext<LyricsActivityAttributes>) -> String {
        if context.isStale { return "等待同步" }
        if context.state.isPreparing { return "准备播放" }
        return context.state.isPlaying ? "正在播放" : "已暂停"
    }
}

private struct LyricsActivityCard: View {
    let context: ActivityViewContext<LyricsActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                LyricsActivityArtwork(fileName: context.state.artworkFileName)
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.state.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(context.state.artist).font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(spacing: 4) {
                    MiuluActivityBrand(size: 24)
                    if !context.state.isPlaying {
                        Text("已暂停").font(.caption2).foregroundStyle(.white.opacity(0.65))
                    }
                }
            }
            LyricsActivityLines(context: context)
        }
        .foregroundStyle(.white)
    }
}

private struct LyricsActivityArtwork: View {
    let fileName: String?
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let image = Self.image(fileName: fileName, size: size) {
                Image(uiImage: image).renderingMode(.original).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.08)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.44, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size / 6))
        .accessibilityHidden(true)
    }

    private static func image(fileName: String?, size: CGFloat) -> UIImage? {
        guard let url = MiuluWidgetSnapshotStore().artworkURL(fileName: fileName),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(size * 3),
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        // Archive at this presentation's point size, not the 512px cache. ActivityKit
        // rejects images larger than their presentation, even with a view frame.
        return UIImage(cgImage: thumbnail, scale: 3, orientation: .up)
    }
}

private struct LyricsActivityLines: View {
    let context: ActivityViewContext<LyricsActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(context.isStale ? "打开 Miulu 同步歌词" : context.state.line)
                .font(.headline).lineLimit(2)
            if !context.isStale, !context.state.secondaryLine.isEmpty {
                Text(context.state.secondaryLine)
                    .font(.subheadline).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Live Activities don't participate in Home Screen widget accent groups.
private struct MiuluActivityBrand: View {
    var size: CGFloat

    var body: some View {
        Image("MiuluActivityMark")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(.mint)
            .accessibilityLabel("Miulu")
    }
}
