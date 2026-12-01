import SwiftUI
import SwiftData

struct NowPlayingView: View {
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var appTheme
    @State private var favoriteErrorMessage = ""
    @State private var isShowingFavoriteError = false

    var body: some View {
        ZStack {
            ArtworkKeyLightBackdrop(
                artworkReference: player.currentTrack?.coverURL,
                fallbackSeed: player.currentTrack?.coverSeed ?? "miulu"
            )

            GeometryReader { geometry in
                if usesWideLayout(in: geometry.size) {
                    wideLayout(in: geometry)
                } else {
                    compactLayout(in: geometry)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("完成") { dismiss() }
            }
        }
        .alert("操作失败", isPresented: $isShowingFavoriteError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(favoriteErrorMessage)
        }
        .environment(\.colorScheme, .dark)
    }

    private func usesWideLayout(in size: CGSize) -> Bool {
        size.width >= 900 && size.height >= 650 && size.width >= size.height * 1.15
    }

    private func wideLayout(in geometry: GeometryProxy) -> some View {
        let size = geometry.size
        let horizontalInset = max(28, size.width * 0.035)
        let columnSpacing = max(36, size.width * 0.045)
        let leftColumnWidth = size.width * 0.30
        let artworkSize = min(size.width * 0.24, size.height * 0.44)
        let topInset = geometry.safeAreaInsets.top + max(56, min(72, size.height * 0.08))
        let playerBottomInset = geometry.safeAreaInsets.bottom
        let lyricsHeight = max(0, size.height - topInset)
        let playerHeight = max(
            0,
            size.height - geometry.safeAreaInsets.top - playerBottomInset
        )

        return HStack(alignment: .bottom, spacing: columnSpacing) {
            VStack(spacing: 0) {
                Spacer(minLength: 16)
                playerContent(artworkSize: artworkSize, spacing: 18)
                Spacer(minLength: 16)
            }
            .frame(width: leftColumnWidth, height: playerHeight)
            .padding(.bottom, playerBottomInset)

            lyricsView(height: lyricsHeight)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, horizontalInset)
        .frame(width: size.width, height: size.height, alignment: .bottom)
    }

    private func compactLayout(in geometry: GeometryProxy) -> some View {
        let size = geometry.size
        let horizontalInset: CGFloat = 28
        let artworkSize = min(
            340,
            max(160, min(size.width - horizontalInset * 2, size.height * 0.42))
        )
        let lyricsHeight = min(260, max(220, size.height * 0.28))
        let bottomInset = max(12, geometry.safeAreaInsets.bottom)

        return VStack(spacing: 12) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 24) {
                    Capsule()
                        .fill(.white.opacity(0.35))
                        .frame(width: 36, height: 5)
                        .padding(.top, 8)

                    playerContent(artworkSize: artworkSize, spacing: 18)
                }
                .padding(.horizontal, horizontalInset)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }

            lyricsView(height: lyricsHeight)
                .padding(.horizontal, horizontalInset)
        }
        .padding(.bottom, bottomInset)
        .frame(width: size.width, height: size.height)
    }

    private func playerContent(artworkSize: CGFloat, spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            ArtworkView(
                seed: player.currentTrack?.coverSeed ?? "miulu",
                url: player.currentTrack?.coverURL,
                cornerRadius: 16,
                showsNote: player.currentTrack == nil,
                targetSize: artworkSize
            )
            .frame(width: artworkSize, height: artworkSize)
            .scaleEffect(player.isPlaying ? 1 : 0.86)
            .shadow(
                color: .black.opacity(player.isPlaying ? 0.45 : 0.2),
                radius: player.isPlaying ? 36 : 12,
                y: 18
            )
            .animation(.spring(duration: 0.45), value: player.isPlaying)

            trackDetails
            NowPlayingProgressControls()
            transportControls
            playbackModeControls
        }
    }

    private var trackDetails: some View {
        VStack(spacing: 6) {
            Text(MusicDisplayText.simplified(player.currentTrack?.name ?? "未在播放"))
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)
            Text(MusicDisplayText.simplified(player.currentTrack?.artistName ?? ""))
                .font(.title3)
                .foregroundStyle(.white.opacity(0.8))
        }
        .foregroundStyle(.white)
    }

    private var transportControls: some View {
        HStack(spacing: 36) {
            Button(action: player.previous) {
                Image(systemName: "backward.fill").font(.title)
            }
            .disabled(!player.canPlayPreviousTrack)
            .opacity(player.canPlayPreviousTrack ? 1 : 0.35)
            .accessibilityLabel("上一首")
            Button(action: player.toggle) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 44))
                    .playbackControlTransition(symbol: player.isPlaying ? "pause.fill" : "play.fill")
            }
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            Button(action: player.next) {
                Image(systemName: "forward.fill").font(.title)
            }
            .disabled(!player.canPlayNextTrack)
            .opacity(player.canPlayNextTrack ? 1 : 0.35)
            .accessibilityLabel("下一首")
        }
        .foregroundStyle(.white)
        .buttonStyle(PlaybackControlButtonStyle())
    }

    private var playbackModeControls: some View {
        HStack {
            Button(action: toggleFavorite) {
                Image(systemName: player.currentTrack?.isFavorite == true ? "star.fill" : "star")
                    .foregroundStyle(
                        player.currentTrack?.isFavorite == true
                            ? appTheme.accentForeground
                            : Color.white
                    )
                    .playbackControlTransition(
                        symbol: player.currentTrack?.isFavorite == true ? "star.fill" : "star",
                        isActive: player.currentTrack?.isFavorite == true
                    )
            }
            .disabled(player.currentTrack == nil)
            .accessibilityLabel(player.currentTrack?.isFavorite == true ? "取消喜欢" : "喜欢")
            Spacer()
            Button {
                player.cycleRepeat()
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(
                        player.repeatMode == .off
                            ? Color.white.opacity(0.7)
                            : appTheme.accentForeground
                    )
                    .playbackControlTransition(
                        symbol: player.repeatMode == .one ? "repeat.1" : "repeat",
                        isActive: player.repeatMode != .off
                    )
            }
            Spacer()
            Button {
                player.isShuffled.toggle()
            } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(
                        player.isShuffled
                            ? appTheme.accentForeground
                            : Color.white.opacity(0.7)
                    )
                    .playbackControlTransition(symbol: "shuffle", isActive: player.isShuffled)
            }
        }
        .font(.title3)
        .buttonStyle(PlaybackControlButtonStyle())
        .padding(.horizontal, 12)
    }

    private func lyricsView(height: CGFloat) -> some View {
        SynchronizedLyricsView(presentation: .nowPlaying)
            .frame(height: height)
    }

    private func toggleFavorite() {
        guard let track = player.currentTrack else { return }
        Task { @MainActor in
            do {
                try await library.toggleFavorite(track, in: modelContext)
            } catch is CancellationError {
                return
            } catch {
                favoriteErrorMessage = error.localizedDescription
                isShowingFavoriteError = true
            }
        }
    }
}

private struct NowPlayingProgressControls: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: { player.currentTime },
                    set: { player.seek($0) }
                ),
                in: 0...max(player.duration, 1)
            )
            .tint(.white)
            HStack {
                Text(player.currentTime.mmss)
                Spacer()
                Text(player.duration.mmss)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
        }
        .padding(.horizontal, 8)
    }
}
