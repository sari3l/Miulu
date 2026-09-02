import SwiftUI

struct PlaylistTrackLayout: Equatable {
    enum Content: Equatable {
        case favorites
        case regular
        case album
    }

    let content: Content
    let ownership: PlaylistOwnership

    init(playlist: Playlist) {
        content = playlist.kind == .favorites ? .favorites : .regular
        ownership = playlist.ownership
    }

    init(content: Content, ownership: PlaylistOwnership) {
        self.content = content
        self.ownership = ownership
    }

    var showsAlbumColumn: Bool { content == .regular }
    var showsSourceColumn: Bool { ownership == .local }
    var usesAlbumSubtitle: Bool { content == .favorites }
}

enum PlaylistTrackColumnMetrics {
    static let favoriteWidth: CGFloat = 24
    static let artworkSize: CGFloat = 46
    static let artistMinWidth: CGFloat = 90
    static let artistIdealWidth: CGFloat = 140
    static let artistMaxWidth: CGFloat = 180
    static let albumMinWidth: CGFloat = 100
    static let albumIdealWidth: CGFloat = 165
    static let albumMaxWidth: CGFloat = 220
    static let sourceWidth: CGFloat = 80
    static let durationWidth: CGFloat = 46
    static let actionsWidth: CGFloat = 28
    static let spacing: CGFloat = 12
    static let favoriteContentSpacing: CGFloat = 6
    static let outerHorizontalPadding: CGFloat = 20
    static let contentHorizontalPadding: CGFloat = 12
    static let contentVerticalPadding: CGFloat = 7
    static let rowCornerRadius: CGFloat = 7

    static var favoriteVisualSlotWidth: CGFloat {
        outerHorizontalPadding + favoriteWidth + favoriteContentSpacing
    }

    static var favoriteVisualCenteringOffset: CGFloat {
        favoriteVisualSlotWidth / 2 - (outerHorizontalPadding + favoriteWidth / 2)
    }

    // Keep separators inside the rounded metadata background so its corners mask the line ends.
    static var separatorLeadingInset: CGFloat {
        outerHorizontalPadding
            + favoriteWidth
            + favoriteContentSpacing
            + rowCornerRadius
    }

    static var separatorTrailingInset: CGFloat {
        outerHorizontalPadding + rowCornerRadius
    }
}

struct PlaylistTrackColumnHeader: View {
    let layout: PlaylistTrackLayout

    var body: some View {
        HStack(spacing: PlaylistTrackColumnMetrics.favoriteContentSpacing) {
            Color.clear
                .frame(width: PlaylistTrackColumnMetrics.favoriteWidth)
                .accessibilityHidden(true)

            HStack(spacing: PlaylistTrackColumnMetrics.spacing) {
                Text("歌曲")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(3)

                Text("艺人")
                    .frame(
                        minWidth: PlaylistTrackColumnMetrics.artistMinWidth,
                        idealWidth: PlaylistTrackColumnMetrics.artistIdealWidth,
                        maxWidth: PlaylistTrackColumnMetrics.artistMaxWidth,
                        alignment: .leading
                    )

                if layout.showsAlbumColumn {
                    Text("专辑")
                        .frame(
                            minWidth: PlaylistTrackColumnMetrics.albumMinWidth,
                            idealWidth: PlaylistTrackColumnMetrics.albumIdealWidth,
                            maxWidth: PlaylistTrackColumnMetrics.albumMaxWidth,
                            alignment: .leading
                        )
                }

                if layout.showsSourceColumn {
                    Text("来源")
                        .frame(
                            width: PlaylistTrackColumnMetrics.sourceWidth,
                            alignment: .leading
                        )
                }

                Text("时长")
                    .frame(
                        width: PlaylistTrackColumnMetrics.durationWidth,
                        alignment: .trailing
                    )

                Color.clear
                    .frame(width: PlaylistTrackColumnMetrics.actionsWidth)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PlaylistTrackColumnMetrics.contentHorizontalPadding)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.vertical, 6)
        .padding(.horizontal, PlaylistTrackColumnMetrics.outerHorizontalPadding)
        .accessibilityElement(children: .combine)
    }
}

