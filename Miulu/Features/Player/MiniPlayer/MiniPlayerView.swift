import SwiftUI

struct MiniPlayerView: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.miniPlayerArtworkSourceID) private var artworkSourceID
#if os(iOS)
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.miniPlayerPlayPauseSourceID) private var playPauseSourceID
    @Environment(\.miniPlayerNextSourceID) private var nextSourceID
    @State private var artworkFrame: CGRect = .zero
    @State private var playPauseFrame: CGRect = .zero
    @State private var nextFrame: CGRect = .zero
#endif

    private var isInline: Bool {
#if os(iOS)
        placement == .inline
#else
        false
#endif
    }

    var body: some View {
        HStack(spacing: isInline ? 8 : 12) {
            Button {
                if let artworkSourceID, player.currentTrack != nil {
                    player.presentNowPlaying(from: artworkSourceID)
                } else {
                    player.presentNowPlaying()
                }
            } label: {
                HStack(spacing: 10) {
                    artwork(size: isInline ? 28 : 32)
                        .musicArtworkSource(id: artworkSourceID)
#if os(iOS)
                        .onGeometryChange(for: CGRect.self) { geometry in
                            geometry.frame(in: .global)
                        } action: { frame in
                            artworkFrame = frame
                        }
                        .preference(key: IOSMiniPlayerArtworkFrameKey.self, value: artworkFrame)
                        // The modal renders the shared cover until it has
                        // completely returned, so never show two copies.
                        .opacity(player.showNowPlaying ? 0 : 1)
#endif
                    VStack(alignment: .leading, spacing: 2) {
                        FavoriteTrackTitle(
                            title: MusicDisplayText.simplified(player.currentTrack?.name ?? "未在播放"),
                            isFavorite: player.currentTrack?.isFavorite == true
                        )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if !isInline, let track = player.currentTrack {
                            Text(player.isResolving ? "正在准备播放…" : MusicDisplayText.simplified(track.artistName))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlaybackControlButtonStyle())
            .accessibilityHint("打开完整播放器")

            if player.currentTrack != nil {
                Button(action: player.toggle) {
                    Group {
                        if player.isResolving {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title3)
                                .playbackControlTransition(symbol: player.isPlaying ? "pause.fill" : "play.fill")
                        }
                    }
                    .frame(width: 44, height: 44)
#if os(iOS)
                    .onGeometryChange(for: CGRect.self) { geometry in
                        geometry.frame(in: .global)
                    } action: { frame in
                        playPauseFrame = frame
                    }
                    .preference(key: IOSMiniPlayerPlayPauseFrameKey.self, value: playPauseFrame)
                    .modifier(IOSMiniPlayerControlSource(sourceID: playPauseSourceID))
                    .opacity(player.showNowPlaying ? 0 : 1)
#endif
                }
                .buttonStyle(PlaybackControlButtonStyle())
                .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
                .disabled(player.isResolving)

                if !isInline {
                    Button(action: player.next) {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
#if os(iOS)
                            .onGeometryChange(for: CGRect.self) { geometry in
                                geometry.frame(in: .global)
                            } action: { frame in
                                nextFrame = frame
                            }
                            .modifier(IOSMiniPlayerControlSource(sourceID: nextSourceID))
                            .opacity(player.showNowPlaying ? 0 : 1)
#endif
                    }
                    .buttonStyle(PlaybackControlButtonStyle())
                    .disabled(!player.canPlayNextTrack)
                    .opacity(player.canPlayNextTrack ? 1 : 0.35)
                    .accessibilityLabel("下一首")
                }
            } else {
                Image(systemName: "play.fill")
                    .font(.title3)
                    .frame(width: 30, height: 36)
                    .foregroundStyle(.secondary)
                if !isInline {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                        .frame(width: 30, height: 36)
                        .foregroundStyle(.secondary)
                }
            }
        }
#if os(iOS)
        .padding(.horizontal, isInline ? 10 : 16)
        .preference(key: IOSMiniPlayerNextFrameKey.self,
                    value: isInline || player.currentTrack == nil ? .zero : nextFrame)
#else
        .padding(.leading, 16)
        .padding(.trailing, 8)
#endif
    }

    @ViewBuilder
    private func artwork(size: CGFloat) -> some View {
        if let track = player.currentTrack {
            ArtworkView(
                seed: track.coverSeed,
                url: track.coverURL,
                cornerRadius: 6,
                showsNote: false,
                targetSize: size
            )
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.quaternary)
                .frame(width: size, height: size)
                .overlay {
                    Image(systemName: "music.note")
                        .font(size > 32 ? .body.weight(.semibold) : .caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
        }
    }
}

#if os(iOS)
/// The full-screen player uses the visible accessory's actual bounds, including
/// its inline placement, as the shared artwork's return destination.
struct IOSMiniPlayerArtworkFrameKey: PreferenceKey {
    static var defaultValue: CGRect { .zero }

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let frame = nextValue()
        if frame.width > 0, frame.height > 0 {
            value = frame
        }
    }
}

struct IOSMiniPlayerPlayPauseFrameKey: PreferenceKey {
    static var defaultValue: CGRect { .zero }

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let frame = nextValue()
        if frame.width > 0, frame.height > 0 { value = frame }
    }
}

struct IOSMiniPlayerNextFrameKey: PreferenceKey {
    static var defaultValue: CGRect { .zero }

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let frame = nextValue()
        if !frame.isEmpty { value = frame }
    }
}

private struct IOSMiniPlayerControlSource: ViewModifier {
    let sourceID: UUID?
    @Environment(PlayerController.self) private var player
    @Environment(\.musicArtworkNamespace) private var namespace

    @ViewBuilder
    func body(content: Content) -> some View {
        if let namespace, let sourceID {
            content.matchedGeometryEffect(id: sourceID, in: namespace, isSource: !player.showNowPlaying)
        } else {
            content
        }
    }
}
#endif
