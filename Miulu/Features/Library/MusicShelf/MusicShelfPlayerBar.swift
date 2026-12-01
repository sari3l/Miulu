#if os(iOS)
import SwiftUI

struct MusicShelfPlayerBar: View {
    let isCompactHeight: Bool
    @Environment(PlayerController.self) private var player
    @LibraryRead private var libraryRead: LibraryReadSnapshot

    var body: some View {
        let _ = libraryRead.revision
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                ArtworkView(
                    seed: player.currentTrack?.coverSeed ?? "music-shelf",
                    url: player.currentTrack?.coverURL,
                    cornerRadius: 6, targetSize: 40
                )
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(MusicDisplayText.simplified(player.currentTrack?.name ?? "未在播放"))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(MusicShelfStyle.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)

                Button(action: player.toggle) {
                    Group {
                        if player.isResolving {
                            ProgressView().tint(MusicShelfStyle.foreground)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        }
                    }
                    .frame(width: 44, height: 44)
                }
                .disabled(player.currentTrack == nil || player.isResolving)
                .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
                .accessibilityIdentifier("music-shelf-play-pause")

                Button(action: player.next) {
                    Image(systemName: "forward.fill").frame(width: 44, height: 44)
                }
                .disabled(!player.canPlayNextTrack)
                .accessibilityLabel("下一首")

                Button(action: player.toggleCurrentTrackFavorite) {
                    Image(systemName: player.currentTrack?.isFavorite == true ? "star.fill" : "star")
                        .frame(width: 44, height: 44)
                }
                .disabled(!player.canFavoriteCurrentTrack)
                .accessibilityLabel(player.currentTrack?.isFavorite == true ? "取消喜爱" : "喜爱")
            }
            .buttonStyle(.plain)
            .font(.body)
            .padding(.horizontal, 10)
            .padding(.vertical, isCompactHeight ? 4 : 10)
            .background(MusicShelfStyle.surface, in: RoundedRectangle(cornerRadius: 18))

            if let error = player.playbackError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(MusicShelfStyle.secondary)
                    .lineLimit(2)
            }
        }
        .foregroundStyle(MusicShelfStyle.foreground)
        .frame(maxWidth: 460)
        .accessibilityIdentifier("music-shelf-player")
    }

    private var subtitle: String {
        if player.isResolving { return "正在准备播放…" }
        return player.currentTrack.map { MusicDisplayText.simplified($0.artistName) } ?? "选一首喜欢的歌"
    }
}
#endif
