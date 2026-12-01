import SwiftUI
import SwiftData

#if os(macOS)
struct MacNowPlayingView: View {
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appTheme) private var appTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var favoriteErrorMessage = ""
    @State private var isShowingFavoriteError = false

    var body: some View {
        GeometryReader { geometry in
            let toolbarInset = max(64, geometry.safeAreaInsets.top + 16)
            let panelWidth = player.nowPlayingPanel == nil
                ? 0
                : geometry.size.width * 0.5
            let stageWidth = geometry.size.width - panelWidth

            HStack(spacing: 0) {
                stage(availableSize: CGSize(width: stageWidth, height: geometry.size.height))
                    .frame(width: stageWidth, height: geometry.size.height)
                    .environment(\.colorScheme, .dark)
                if let panel = player.nowPlayingPanel {
                    ZStack {
                        Group {
                            switch panel {
                            case .lyrics:
                                SynchronizedLyricsView(presentation: .nowPlaying)
                                    .padding(.top, toolbarInset)
                            case .queue:
                                QueueInspectorView(
                                    presentation: .nowPlaying,
                                    topContentInset: toolbarInset
                                )
                            }
                        }
                        .id(panel)
                        .transition(.opacity)
                    }
                    .frame(width: panelWidth, height: geometry.size.height)
                    .environment(\.colorScheme, .dark)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(reduceMotion ? nil : PlaybackControlMotion.panel, value: player.nowPlayingPanel)
        }
        .background { backdrop }
        .overlay(alignment: .top) {
            HStack(spacing: 16) {
                // The window's own traffic lights stay above this overlay.
                Color.clear
                    .frame(width: 54, height: 16)
                    .accessibilityHidden(true)
                Button(action: player.dismissNowPlaying) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(PlaybackControlButtonStyle())
                .glassEffect(.clear, in: .capsule)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭播放页")
                .help("关闭播放页（Esc）")
                Spacer()
                NowPlayingVolumeControls()
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .background {
                Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture())
            }
        }
        .overlay(alignment: .bottomTrailing) {
            accessoryCluster
                .padding(.trailing, 18)
                .padding(.bottom, 16)
        }
        .onExitCommand {
            player.dismissNowPlaying()
        }
        .alert("操作失败", isPresented: $isShowingFavoriteError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(favoriteErrorMessage)
        }
    }

    private var accessoryCluster: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 4) {
                accessoryButton(
                    title: "歌词",
                    systemName: "quote.bubble",
                    isActive: player.nowPlayingPanel == .lyrics,
                    action: player.toggleNowPlayingLyrics
                )
                accessoryButton(
                    title: "播放队列",
                    systemName: "list.bullet",
                    isActive: player.nowPlayingPanel == .queue,
                    action: player.toggleNowPlayingQueue
                )
            }
            .padding(4)
            .glassEffect(
                .regular.tint(.white.opacity(0.18)).interactive(),
                in: .capsule
            )
        }
    }

    private func accessoryButton(
        title: String,
        systemName: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)
                .background {
                    Circle()
                        .fill(.white.opacity(isActive ? 0.42 : 0))
                }
                .contentShape(.circle)
                .playbackControlTransition(symbol: systemName, isActive: isActive)
        }
        .buttonStyle(PlaybackControlButtonStyle())
        .accessibilityLabel(title)
        .accessibilityValue(isActive ? "已显示" : "已隐藏")
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(isActive ? "隐藏\(title)" : "显示\(title)")
    }

    private var backdrop: some View {
        ArtworkKeyLightBackdrop(
            artworkReference: player.currentTrack?.coverURL,
            fallbackSeed: player.currentTrack?.coverSeed ?? "miulu"
        )
    }

    private func stage(availableSize: CGSize) -> some View {
        let widthBasedArtworkSide = min(max(availableSize.width * 0.42, 260), 520)
        let artworkSide = min(widthBasedArtworkSide, availableSize.height * 0.46)
        let contentWidth = min(max(artworkSide * 1.36, 300), 720)

        return VStack(alignment: .leading, spacing: 16) {
            Spacer(minLength: 24)
            artworkCard(size: artworkSide)
                .frame(width: artworkSide, height: artworkSide)
                .frame(maxWidth: .infinity, alignment: .center)
            HStack(alignment: .bottom, spacing: 16) {
                trackMetadata
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)

                if let track = player.currentTrack {
                    HStack(spacing: 8) {
                        favoriteButton(for: track)
                        CurrentTrackActionsMenu(track: track)
                    }
                }
            }
            MacNowPlayingProgressControls(hasTrack: player.currentTrack != nil)

            HStack(spacing: 0) {
                transportButton("shuffle", active: player.isShuffled) {
                    player.isShuffled.toggle()
                }
                Spacer(minLength: 28)
                transportButton("backward.fill") { player.previous() }
                    .disabled(!player.canPlayPreviousTrack)
                    .opacity(player.canPlayPreviousTrack ? 1 : 0.35)
                    .accessibilityLabel("上一首")
                Spacer(minLength: 28)
                Button(action: player.toggle) {
                    ZStack {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28))
                            .opacity(player.isResolving ? 0 : 1)
                            .playbackControlTransition(symbol: player.isPlaying ? "pause.fill" : "play.fill")
                        if player.isResolving {
                            ProgressView().controlSize(.small).tint(.white)
                        }
                    }
                    .frame(width: 40, height: 40)
                }
                .buttonStyle(PlaybackControlButtonStyle())
                .accessibilityLabel(player.isResolving ? "正在准备播放" : player.isPlaying ? "暂停" : "播放")
                .disabled(player.currentTrack == nil || player.isResolving)
                Spacer(minLength: 28)
                transportButton("forward.fill") { player.next() }
                    .disabled(!player.canPlayNextTrack)
                    .opacity(player.canPlayNextTrack ? 1 : 0.35)
                    .accessibilityLabel("下一首")
                Spacer(minLength: 28)
                transportButton(player.repeatMode == .one ? "repeat.1" : "repeat", active: player.repeatMode != .off) {
                    player.cycleRepeat()
                }
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: 24)
        }
        .frame(width: contentWidth, height: availableSize.height)
        .foregroundStyle(.white)
        .frame(width: availableSize.width, height: availableSize.height, alignment: .center)
    }

    private var trackMetadata: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(MusicDisplayText.simplified(player.currentTrack?.name ?? "未在播放"))
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)

            Text(MusicDisplayText.simplified(player.currentTrack.map(trackSubtitle) ?? " "))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(player.currentTrack == nil ? 0 : 1)

        }
        .accessibilityElement(children: .combine)
    }

    private func favoriteButton(for track: Track) -> some View {
        Button {
            toggleFavorite(track)
        } label: {
            Image(systemName: track.isFavorite ? "star.fill" : "star")
                .font(.body.weight(.semibold))
                .foregroundStyle(track.isFavorite ? appTheme.accentForeground : Color.primary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .playbackControlTransition(symbol: track.isFavorite ? "star.fill" : "star", isActive: track.isFavorite)
        }
        .buttonStyle(PlaybackControlButtonStyle())
        .accessibilityLabel(track.isFavorite ? "取消喜欢" : "喜欢")
        .help(track.isFavorite ? "取消喜欢" : "喜欢")
    }

    private func toggleFavorite(_ track: Track) {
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

    private func trackSubtitle(_ track: Track) -> String {
        guard !track.albumName.isEmpty else { return track.artistName }
        return "\(track.artistName) — \(track.albumName)"
    }

    private func artworkCard(size: CGFloat) -> some View {
        Group {
            if let track = player.currentTrack {
                ArtworkView(
                    seed: track.coverSeed,
                    url: track.coverURL,
                    cornerRadius: 14,
                    showsNote: false,
                    targetSize: size
                )
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.88))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: 72, weight: .regular))
                            .foregroundStyle(.gray.opacity(0.55))
                    }
            }
        }
        .shadow(color: .black.opacity(0.28), radius: 18, y: 10)
    }

    private func transportButton(_ systemName: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .foregroundStyle(
                    active ? appTheme.accentForeground : Color.white.opacity(0.78)
                )
                .frame(width: 28, height: 28)
                .playbackControlTransition(symbol: systemName, isActive: active)
        }
        .buttonStyle(PlaybackControlButtonStyle())
    }
}

private struct MacNowPlayingProgressControls: View {
    let hasTrack: Bool

    var body: some View {
        VStack(spacing: 6) {
            MacNowPlayingProgressSlider()
            ZStack {
                MacNowPlayingProgressTiming(hasTrack: hasTrack)

                PlaybackQualityMenu()
                    .opacity(hasTrack ? 1 : 0)
                    .allowsHitTesting(hasTrack)
                    .accessibilityHidden(!hasTrack)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.5))
        }
        .disabled(!hasTrack)
    }
}

private struct MacNowPlayingProgressSlider: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        Slider(
            value: Binding(
                get: { player.currentTime },
                set: { player.seek($0) }
            ),
            in: 0...max(player.duration, 1)
        )
        .tint(.white.opacity(0.85))
    }
}

private struct MacNowPlayingProgressTiming: View {
    @Environment(PlayerController.self) private var player

    let hasTrack: Bool

    var body: some View {
        HStack {
            Text(hasTrack ? player.currentTime.mmss : "--:--")
            Spacer()
            Text(hasTrack ? player.duration.mmss : "--:--")
        }
    }
}
#endif
