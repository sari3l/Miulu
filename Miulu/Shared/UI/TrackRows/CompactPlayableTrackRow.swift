import SwiftUI

struct CompactPlayableTrackRow<AddControl: View, ActionsControl: View>: View {
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme

    let artworkSeed: String
    let artworkURL: String?
    let name: String
    let subtitle: String
    let isCurrent: Bool
    let isPlaying: Bool
    let isPlaybackActive: Bool
    let isHovering: Bool
    let isInteractionFocused: Bool
    let showsBottomSeparator: Bool
    let play: () -> Void
    let togglePlayback: () -> Void
    private let addControl: AddControl
    private let actionsControl: ActionsControl

    @FocusState private var isArtworkControlFocused: Bool
    @FocusState private var isMetadataControlFocused: Bool

    init(
        artworkSeed: String,
        artworkURL: String?,
        name: String,
        subtitle: String,
        isCurrent: Bool,
        isPlaying: Bool,
        isPlaybackActive: Bool,
        isHovering: Bool,
        isInteractionFocused: Bool,
        showsBottomSeparator: Bool = false,
        play: @escaping () -> Void,
        togglePlayback: @escaping () -> Void,
        @ViewBuilder addControl: () -> AddControl,
        @ViewBuilder actionsControl: () -> ActionsControl
    ) {
        self.artworkSeed = artworkSeed
        self.artworkURL = artworkURL
        self.name = name
        self.subtitle = subtitle
        self.isCurrent = isCurrent
        self.isPlaying = isPlaying
        self.isPlaybackActive = isPlaybackActive
        self.isHovering = isHovering
        self.isInteractionFocused = isInteractionFocused
        self.showsBottomSeparator = showsBottomSeparator
        self.play = play
        self.togglePlayback = togglePlayback
        self.addControl = addControl()
        self.actionsControl = actionsControl()
    }

    var body: some View {
        HStack(spacing: 10) {
            artworkControl

            Button(action: play) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(MusicDisplayText.simplified(name))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(
                            isCurrent
                                ? appTheme.accentText(in: colorScheme)
                                : .primary
                        )
                        .lineLimit(1)

                    Text(MusicDisplayText.simplified(subtitle))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($isMetadataControlFocused)
            .accessibilityLabel("播放\(name)")
            .accessibilityValue(
                isCurrent
                    ? (isPlaying ? "正在播放" : "已暂停")
                    : "未播放"
            )

            HStack(spacing: 2) {
                addControl
                actionsControl
            }
            .fixedSize()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            showsRowHighlight ? Color.primary.opacity(0.07) : .clear,
            in: .rect(cornerRadius: 7)
        )
        .contentShape(.rect(cornerRadius: 7))
        .overlay(alignment: .bottom) {
            if showsBottomSeparator {
                Divider()
                    .padding(.horizontal, 6)
                    .offset(y: 3)
                    .accessibilityHidden(true)
            }
        }
        .animation(
            showsRowHighlight ? .easeInOut(duration: 0.14) : nil,
            value: showsRowHighlight
        )
    }

    @ViewBuilder
    private var artworkControl: some View {
#if os(iOS)
        IOSNowPlayingArtworkButton(title: name, isCurrent: isCurrent, play: play) {
            ArtworkView(seed: artworkSeed, url: artworkURL, cornerRadius: 5,
                        showsNote: false, targetSize: 52)
                .frame(width: 52, height: 52)
        }
#else
        legacyArtworkControl
#endif
    }

    private var legacyArtworkControl: some View {
        ArtworkView(
            seed: artworkSeed,
            url: artworkURL,
            cornerRadius: 5,
            showsNote: false,
            targetSize: 54
        )
        .frame(width: 52, height: 52)
        .overlay {
            ZStack {
                if isCurrent && isPlaybackActive && !showsPlaybackButton {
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
            .animation(
                showsPlaybackButton ? .easeInOut(duration: 0.14) : nil,
                value: showsPlaybackButton
            )
            .animation(.easeInOut(duration: 0.14), value: isPlaying)
        }
    }

    private var showsRowHighlight: Bool {
        isHovering
            || isInteractionFocused
            || isArtworkControlFocused
            || isMetadataControlFocused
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
