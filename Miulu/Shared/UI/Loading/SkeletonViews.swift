import SwiftUI

struct SkeletonBlock: View {
    var cornerRadius: CGFloat = 8
    var isAnimated = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skeletonShimmerPosition) private var sharedShimmerPosition

    var body: some View {
        if reduceMotion || !isAnimated {
            surface(shimmerPosition: nil)
        } else if let sharedShimmerPosition {
            surface(shimmerPosition: sharedShimmerPosition)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 16)) { context in
                surface(
                    shimmerPosition: SkeletonAnimation.shimmerPosition(at: context.date)
                )
            }
        }
    }

    private func surface(shimmerPosition: CGFloat?) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.secondary.opacity(0.11))
            .overlay {
                if let shimmerPosition {
                    LinearGradient(
                        colors: [.clear, Color.white.opacity(0.16), .clear],
                        startPoint: UnitPoint(x: shimmerPosition - 0.42, y: 0.5),
                        endPoint: UnitPoint(x: shimmerPosition + 0.42, y: 0.5)
                    )
                }
            }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
    }
}

struct SkeletonLoadingGroup<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skeletonShimmerPosition) private var inheritedShimmerPosition

    @ViewBuilder let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if reduceMotion || inheritedShimmerPosition != nil {
            content
        } else {
            TimelineView(.animation(minimumInterval: 1 / 16)) { context in
                content.environment(
                    \.skeletonShimmerPosition,
                    SkeletonAnimation.shimmerPosition(at: context.date)
                )
            }
        }
    }
}

private enum SkeletonAnimation {
    static func shimmerPosition(at date: Date) -> CGFloat {
        let duration = 1.7
        let progress = date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: duration) / duration
        return CGFloat(progress * 1.9) - 0.45
    }
}


struct MediaGridSkeleton: View {
    var count: Int = 10
    var minimumCardWidth: CGFloat = 170
    var maximumColumns: Int = 5

    var body: some View {
        SkeletonLoadingGroup {
            ResponsiveMediaGrid(
                items: (0..<max(0, count)).map { SkeletonGridItem(id: $0) },
                minimumCardWidth: minimumCardWidth,
                maximumColumns: maximumColumns
            ) { _ in
                MediaCardSkeleton()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载内容")
    }
}

private struct SkeletonGridItem: Identifiable {
    let id: Int
}

struct TrackListSkeleton: View {
    var rowCount: Int = 6
    var leadingAccessoryWidth: CGFloat = 0

    var body: some View {
        SkeletonLoadingGroup {
            VStack(spacing: 0) {
                ForEach(0..<max(0, rowCount), id: \.self) { index in
                    HStack(spacing: 12) {
                        if leadingAccessoryWidth > 0 {
                            Color.clear
                                .frame(width: leadingAccessoryWidth)
                                .accessibilityHidden(true)
                        }

                        SkeletonBlock(cornerRadius: 5)
                            .frame(width: 46, height: 46)

                        VStack(alignment: .leading, spacing: 7) {
                            SkeletonBlock(cornerRadius: 4, isAnimated: false)
                                .frame(maxWidth: 220, minHeight: 13, maxHeight: 13)
                            SkeletonBlock(cornerRadius: 3, isAnimated: false)
                                .frame(maxWidth: 140, minHeight: 10, maxHeight: 10)
                        }

                        Spacer(minLength: 20)

                        SkeletonBlock(cornerRadius: 3, isAnimated: false)
                            .frame(width: 44, height: 10)
                    }
                    .padding(.vertical, 8)

                    if index < rowCount - 1 {
                        Divider()
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载歌曲")
    }
}

