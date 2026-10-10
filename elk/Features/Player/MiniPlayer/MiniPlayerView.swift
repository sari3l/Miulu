import SwiftUI

struct MiniPlayerView: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.miniPlayerArtworkSourceID) private var artworkSourceID
#if os(iOS)
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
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
                    artwork(size: isInline ? 28 : 40)
                        .musicArtworkSource(id: artworkSourceID)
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
                }
                .buttonStyle(PlaybackControlButtonStyle())
                .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
                .disabled(player.isResolving)

                if !isInline {
                    Button(action: player.next) {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(PlaybackControlButtonStyle())
                    .disabled(player.currentTrack == nil)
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
        .padding(.horizontal, isInline ? 6 : 8)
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
