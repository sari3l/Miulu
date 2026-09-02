import SwiftUI

struct PlaylistTrackListSkeleton: View {
    let layout: PlaylistTrackLayout
    var rowCount: Int = 7

    var body: some View {
        SkeletonLoadingGroup {
            VStack(spacing: 0) {
                ForEach(0..<max(0, rowCount), id: \.self) { index in
                    skeletonRow(at: index)

                    if index < rowCount - 1 {
                        Divider()
                            .padding(
                                .leading,
                                PlaylistTrackColumnMetrics.separatorLeadingInset
                            )
                            .padding(
                                .trailing,
                                PlaylistTrackColumnMetrics.separatorTrailingInset
                            )
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载歌曲")
    }

    private func skeletonRow(at index: Int) -> some View {
        HStack(spacing: PlaylistTrackColumnMetrics.favoriteContentSpacing) {
            SkeletonBlock(cornerRadius: 6)
                .frame(width: 12, height: 12)
                .frame(
                    width: PlaylistTrackColumnMetrics.favoriteWidth,
                    height: 28
                )

            HStack(spacing: 10) {
                SkeletonBlock(cornerRadius: 5)
                    .frame(
                        width: PlaylistTrackColumnMetrics.artworkSize,
                        height: PlaylistTrackColumnMetrics.artworkSize
                    )

                HStack(spacing: PlaylistTrackColumnMetrics.spacing) {
                    VStack(alignment: .leading, spacing: 6) {
                        skeletonLine(maxWidth: titleWidth(at: index), height: 13)

                        if layout.usesAlbumSubtitle {
                            skeletonLine(maxWidth: subtitleWidth(at: index))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(3)

                    skeletonLine(maxWidth: artistWidth(at: index))
                        .frame(
                            minWidth: PlaylistTrackColumnMetrics.artistMinWidth,
                            idealWidth: PlaylistTrackColumnMetrics.artistIdealWidth,
                            maxWidth: PlaylistTrackColumnMetrics.artistMaxWidth,
                            alignment: .leading
                        )

                    if layout.showsAlbumColumn {
                        skeletonLine(maxWidth: albumWidth(at: index))
                            .frame(
                                minWidth: PlaylistTrackColumnMetrics.albumMinWidth,
                                idealWidth: PlaylistTrackColumnMetrics.albumIdealWidth,
                                maxWidth: PlaylistTrackColumnMetrics.albumMaxWidth,
                                alignment: .leading
                            )
                    }

                    if layout.showsSourceColumn {
                        SkeletonBlock(cornerRadius: 5)
                            .frame(width: 54, height: 18)
                            .frame(
                                width: PlaylistTrackColumnMetrics.sourceWidth,
                                alignment: .leading
                            )
                    }

                    skeletonLine(maxWidth: durationWidth(at: index))
                        .frame(
                            width: PlaylistTrackColumnMetrics.durationWidth,
                            alignment: .trailing
                        )

                    Color.clear
                        .frame(width: PlaylistTrackColumnMetrics.actionsWidth)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, PlaylistTrackColumnMetrics.contentHorizontalPadding)
            .padding(.vertical, PlaylistTrackColumnMetrics.contentVerticalPadding)
        }
        .padding(.horizontal, PlaylistTrackColumnMetrics.outerHorizontalPadding)
    }

    private func skeletonLine(maxWidth: CGFloat, height: CGFloat = 10) -> some View {
        SkeletonBlock(cornerRadius: height / 2)
            .frame(maxWidth: maxWidth, minHeight: height, maxHeight: height)
    }

    private func titleWidth(at index: Int) -> CGFloat {
        [210, 168, 232, 184][index % 4]
    }

    private func subtitleWidth(at index: Int) -> CGFloat {
        [132, 104, 148][index % 3]
    }

    private func artistWidth(at index: Int) -> CGFloat {
        [112, 86, 126, 98][index % 4]
    }

    private func albumWidth(at index: Int) -> CGFloat {
        [146, 118, 174, 132][index % 4]
    }

    private func durationWidth(at index: Int) -> CGFloat {
        [34, 38, 31][index % 3]
    }
}

