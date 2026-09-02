import SwiftUI

private struct HoverRevealFavoriteButton<Label: View>: View {
    let isFavorite: Bool
    let isHoveringInExpandedRegion: Bool
    let accessibilityLabel: String
    let accessibilityValue: String
    let action: () -> Void
    private let label: Label

    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    init(
        isFavorite: Bool,
        isHoveringInExpandedRegion: Bool = false,
        accessibilityLabel: String,
        accessibilityValue: String,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) {
        self.isFavorite = isFavorite
        self.isHoveringInExpandedRegion = isHoveringInExpandedRegion
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValue = accessibilityValue
        self.action = action
        self.label = label()
    }

    var body: some View {
        Button(action: action) {
            label
                .opacity(showsIcon ? 1 : 0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .focused($isFocused)
        .onHover { isHovering = $0 }
        .animation(.easeInOut(duration: 0.12), value: showsIcon)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
    }

    private var showsIcon: Bool {
        isFavorite || isHovering || isHoveringInExpandedRegion || isFocused
    }
}

struct TrackMetadataRow: View {
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme

    let artworkSeed: String
    let artworkURL: String?
    let name: String
    let artistName: String
    let albumName: String
    let duration: TimeInterval
    let isFavorite: Bool
    let isCurrent: Bool
    let isPlaying: Bool
    let isHovering: Bool
    var index: Int? = nil
    var sourceName: String? = nil
    var showsFavoriteControl = true
    var showsActionsSlot = false
    let accessibilitySourceName: String
    let play: () -> Void
    let togglePlayback: () -> Void
    let toggleFavorite: () -> Void

    @FocusState private var isArtworkControlFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            if let index {
                Text("\(index)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 24, alignment: .trailing)
                    .padding(.trailing, 12)
                    .accessibilityHidden(true)
            }

            artworkControl
                .padding(.trailing, 12)

            Button(action: play) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(name)
                            .foregroundStyle(
                                isCurrent
                                    ? appTheme.accentText(in: colorScheme)
                                    : .primary
                            )
                            .lineLimit(1)

                        if let sourceName {
                            Text(sourceName)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                                .fixedSize()
                        }
                    }

                    Text(artistName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 12)
                .contentShape(Rectangle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .buttonStyle(.plain)
            .layoutPriority(2)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint("从头播放歌曲")

            if showsFavoriteControl {
                HoverRevealFavoriteButton(
                    isFavorite: isFavorite,
                    isHoveringInExpandedRegion: isHovering,
                    accessibilityLabel: isFavorite ? "取消喜欢" : "喜欢",
                    accessibilityValue: name,
                    action: toggleFavorite
                ) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .font(.subheadline)
                        .foregroundStyle(isFavorite ? appTheme.accentForeground : .secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
            }

            Button(action: play) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        Text(albumName.isEmpty ? "未知专辑" : albumName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(minWidth: 88, idealWidth: 170, maxWidth: 220, alignment: .leading)

                        durationLabel
                    }

                    durationLabel
                }
                .padding(.leading, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(0)
            .accessibilityHidden(true)

            if showsActionsSlot {
                Color.clear
                    .frame(width: 32, height: 28)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            isHovering ? Color.primary.opacity(0.07) : .clear,
            in: .rect(cornerRadius: 7)
        )
        .contentShape(.rect(cornerRadius: 7))
        .animation(.easeInOut(duration: 0.14), value: isHovering)
    }

    private var accessibilityLabel: String {
        let album = albumName.isEmpty ? "未知专辑" : albumName
        let durationText = duration > 0 ? duration.mmss : "未知时长"
        let favorite = isFavorite ? "已喜欢" : "未喜欢"
        let position = index.map { "第\($0)首，" } ?? ""
        return "\(position)\(name)，\(artistName)，专辑\(album)，时长\(durationText)，\(favorite)，来源\(accessibilitySourceName)"
    }

    private var durationLabel: some View {
        Text(duration > 0 ? duration.mmss : "—")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: 40, alignment: .trailing)
    }

    private var artworkControl: some View {
        ArtworkView(
            seed: artworkSeed,
            url: artworkURL,
            cornerRadius: 5,
            showsNote: false,
            targetSize: 46
        )
        .frame(width: 46, height: 46)
        .overlay {
            ZStack {
                if isCurrent && isPlaying && !showsPlaybackButton {
                    Color.black.opacity(0.18)
                    AnimatedNowPlayingWaveform()
                        .foregroundStyle(.white)
                }

                Button(action: playbackButtonAction) {
                    ZStack {
                        Color.black.opacity(0.32)
                        Image(
                            systemName: isCurrent && isPlaying
                                ? "pause.fill"
                                : "play.fill"
                        )
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($isArtworkControlFocused)
                .opacity(showsPlaybackButton ? 1 : 0)
                .allowsHitTesting(showsPlaybackButton)
                .accessibilityLabel(
                    isCurrent && isPlaying ? "暂停\(name)" : "播放\(name)"
                )
                .accessibilityValue(
                    isCurrent
                        ? (isPlaying ? "正在播放" : "已暂停")
                        : "未播放"
                )
            }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: 5))
            .animation(.easeInOut(duration: 0.14), value: showsPlaybackButton)
            .animation(.easeInOut(duration: 0.14), value: isPlaying)
        }
    }

    private var showsPlaybackButton: Bool {
#if os(macOS)
        isHovering || isArtworkControlFocused
#else
        true
#endif
    }

    private func playbackButtonAction() {
        if isCurrent {
            togglePlayback()
        } else {
            play()
        }
    }
}


struct PlaylistTrackMetadataRow: View {
    @Environment(\.appTheme) private var appTheme

    let artworkSeed: String
    let artworkURL: String?
    let name: String
    let artistName: String
    let albumName: String
    let source: CatalogSource
    let duration: TimeInterval
    let isFavorite: Bool
    let layout: PlaylistTrackLayout
    let isCurrent: Bool
    let isPlaying: Bool
    let isHovering: Bool
    let play: () -> Void
    let togglePlayback: () -> Void
    let restart: () -> Void
    let toggleFavorite: () -> Void
    @State private var isFavoriteGutterHovering = false
    @FocusState private var isArtworkControlFocused: Bool

    var body: some View {
        HStack(spacing: PlaylistTrackColumnMetrics.favoriteContentSpacing) {
            favoriteButton

            HStack(spacing: 10) {
                artworkControl

                HStack(spacing: PlaylistTrackColumnMetrics.spacing) {
                    songMetadata

                    Text(artistName)
                        .font(.caption)
                        .foregroundStyle(secondaryForeground)
                        .lineLimit(1)
                        .frame(
                            minWidth: PlaylistTrackColumnMetrics.artistMinWidth,
                            idealWidth: PlaylistTrackColumnMetrics.artistIdealWidth,
                            maxWidth: PlaylistTrackColumnMetrics.artistMaxWidth,
                            alignment: .leading
                        )

                    if layout.showsAlbumColumn {
                        Text(resolvedAlbumName)
                            .font(.caption)
                            .foregroundStyle(secondaryForeground)
                            .lineLimit(1)
                            .frame(
                                minWidth: PlaylistTrackColumnMetrics.albumMinWidth,
                                idealWidth: PlaylistTrackColumnMetrics.albumIdealWidth,
                                maxWidth: PlaylistTrackColumnMetrics.albumMaxWidth,
                                alignment: .leading
                            )
                    }

                    if layout.showsSourceColumn {
                        SourceBadge(source: source, isEmphasized: isCurrent)
                            .frame(
                                width: PlaylistTrackColumnMetrics.sourceWidth,
                                alignment: .leading
                            )
                    }

                    Text(duration > 0 ? duration.mmss : "—")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(secondaryForeground)
                        .frame(
                            width: PlaylistTrackColumnMetrics.durationWidth,
                            alignment: .trailing
                        )

                    Color.clear
                        .frame(width: PlaylistTrackColumnMetrics.actionsWidth)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: restart)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityHint("双击鼠标从头播放")
                .accessibilityAction(named: "从头播放", restart)
                .accessibilityAction(
                    named: isCurrent && isPlaying ? "暂停" : "播放",
                    togglePlayback
                )
            }
            .padding(.horizontal, PlaylistTrackColumnMetrics.contentHorizontalPadding)
            .padding(.vertical, PlaylistTrackColumnMetrics.contentVerticalPadding)
            .background(
                rowBackground,
                in: .rect(cornerRadius: PlaylistTrackColumnMetrics.rowCornerRadius)
            )
            .contentShape(.rect(cornerRadius: PlaylistTrackColumnMetrics.rowCornerRadius))
            .animation(.easeInOut(duration: 0.14), value: isHovering)
            .animation(.easeInOut(duration: 0.14), value: isCurrent)
        }
        .padding(.horizontal, PlaylistTrackColumnMetrics.outerHorizontalPadding)
        .background(alignment: .leading) {
            Color.clear
                .frame(width: favoriteGutterWidth)
                .contentShape(Rectangle())
                .onHover { isFavoriteGutterHovering = $0 }
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private var favoriteButton: some View {
        HoverRevealFavoriteButton(
            isFavorite: isFavorite,
            isHoveringInExpandedRegion: isFavoriteGutterHovering,
            accessibilityLabel: isFavorite ? "取消喜欢" : "喜欢",
            accessibilityValue: name,
            action: toggleFavorite
        ) {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(
                    isFavorite ? appTheme.accentForeground : Color.secondary.opacity(0.55)
                )
                .frame(
                    width: PlaylistTrackColumnMetrics.favoriteWidth,
                    height: 28
                )
                .contentShape(Rectangle())
        }
        .offset(x: PlaylistTrackColumnMetrics.favoriteVisualCenteringOffset)
    }

    private var favoriteGutterWidth: CGFloat {
        PlaylistTrackColumnMetrics.outerHorizontalPadding
            + PlaylistTrackColumnMetrics.favoriteWidth
            + PlaylistTrackColumnMetrics.favoriteContentSpacing
            + PlaylistTrackColumnMetrics.contentHorizontalPadding
    }

    private var songMetadata: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
                .foregroundStyle(primaryForeground)
                .lineLimit(1)

            if layout.usesAlbumSubtitle {
                Text(resolvedAlbumName)
                    .font(.caption)
                    .foregroundStyle(secondaryForeground)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(3)
    }

    private var artworkControl: some View {
        ArtworkView(
            seed: artworkSeed,
            url: artworkURL,
            cornerRadius: 5,
            showsNote: false,
            targetSize: PlaylistTrackColumnMetrics.artworkSize
        )
        .frame(
            width: PlaylistTrackColumnMetrics.artworkSize,
            height: PlaylistTrackColumnMetrics.artworkSize
        )
        .overlay {
            ZStack {
                if isCurrent && isPlaying && !showsPlaybackButton {
                    Color.black.opacity(0.18)
                    AnimatedNowPlayingWaveform()
                        .foregroundStyle(.white)
                }

                Button(action: playbackButtonAction) {
                    ZStack {
                        Color.black.opacity(0.32)
                        Image(
                            systemName: isCurrent && isPlaying
                                ? "pause.fill"
                                : "play.fill"
                        )
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($isArtworkControlFocused)
                .opacity(showsPlaybackButton ? 1 : 0)
                .allowsHitTesting(showsPlaybackButton)
                .accessibilityLabel(
                    isCurrent && isPlaying ? "暂停\(name)" : "播放\(name)"
                )
                .accessibilityValue(
                    isCurrent
                        ? (isPlaying ? "正在播放" : "已暂停")
                        : "未播放"
                )
            }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: 5))
            .animation(.easeInOut(duration: 0.14), value: isHovering)
            .animation(.easeInOut(duration: 0.14), value: isArtworkControlFocused)
            .animation(.easeInOut(duration: 0.14), value: isPlaying)
        }
    }

    private var showsPlaybackButton: Bool {
#if os(macOS)
        isHovering || isArtworkControlFocused
#else
        true
#endif
    }

    private func playbackButtonAction() {
        if isCurrent {
            togglePlayback()
        } else {
            play()
        }
    }

    private var rowBackground: Color {
        if isCurrent { return appTheme.tint }
        return isHovering ? Color.primary.opacity(0.07) : .clear
    }

    private var primaryForeground: Color {
        isCurrent ? .white : .primary
    }

    private var secondaryForeground: Color {
        isCurrent ? .white.opacity(0.78) : .secondary
    }

    private var resolvedAlbumName: String {
        albumName.isEmpty ? "未知专辑" : albumName
    }

    private var accessibilityLabel: String {
        let durationText = duration > 0 ? duration.mmss : "未知时长"
        let favorite = isFavorite ? "已喜欢" : "未喜欢"
        return "\(name)，\(artistName)，专辑\(resolvedAlbumName)，来源\(source.displayName)，时长\(durationText)，\(favorite)"
    }
}

struct AnimatedNowPlayingWaveform: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            bars(phase: 0)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 12)) { context in
                bars(phase: context.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func bars(phase: TimeInterval) -> some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .frame(
                        width: 3,
                        height: barHeight(index: index, phase: phase)
                    )
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private func barHeight(index: Int, phase: TimeInterval) -> CGFloat {
        guard !reduceMotion else {
            return [9, 17, 13, 20][index]
        }
        let speed = 3.0 + (Double(index) * 0.45)
        let wave = (sin((phase * speed) + (Double(index) * 1.35)) + 1) / 2
        return 7 + (CGFloat(wave) * 14)
    }
}
