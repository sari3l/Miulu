import SwiftUI
import SwiftData

#if os(macOS)
struct PlaybackQualityMenu: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        Menu {
            ForEach(PlaybackQuality.allCases) { quality in
                Button {
                    player.selectPlaybackQuality(quality)
                } label: {
                    if player.preferredQuality == quality {
                        Label(menuTitle(for: quality), systemImage: "checkmark")
                    } else {
                        Text(menuTitle(for: quality))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if player.isSwitchingQuality {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Text(menuTitle(for: player.preferredQuality))
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .frame(minWidth: 48, minHeight: 24)
            .background(.primary.opacity(0.14), in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(.primary.opacity(0.78), lineWidth: 1.5)
            }
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .fixedSize()
        .disabled(player.isSwitchingQuality)
        .help(helpText)
        .accessibilityLabel("播放音质")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("打开菜单选择播放音质")
    }

    private func menuTitle(for quality: PlaybackQuality) -> String {
        switch quality {
        case .standard: "标准"
        case .higher: "较高"
        case .high: "高品质"
        case .lossless: "无损"
        case .hiRes: "Hi-Res"
        }
    }

    private var helpText: String {
        if player.isSwitchingQuality {
            return "正在切换到\(menuTitle(for: player.preferredQuality))"
        }
        return "选择播放音质"
    }

    private var accessibilityValue: String {
        if player.isSwitchingQuality {
            return "正在切换到\(menuTitle(for: player.preferredQuality))"
        }
        return "偏好\(menuTitle(for: player.preferredQuality))"
    }
}

struct CurrentTrackActionsMenu: View {
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var errorMessage = ""
    @State private var isShowingError = false

    let track: Track

    var body: some View {
        Menu {
            Button(action: player.toggle) {
                Label(
                    player.isPlaying ? "暂停" : "播放",
                    systemImage: player.isPlaying ? "pause.fill" : "play.fill"
                )
            }

            Divider()

            Button(action: toggleFavorite) {
                Label(
                    track.isFavorite ? "取消喜欢" : "喜欢",
                    systemImage: track.isFavorite ? "heart.slash" : "heart"
                )
            }

            Menu {
                if addDestinations.isEmpty {
                    Text("没有可添加的歌单")
                        .disabled(true)
                } else {
                    ForEach(addDestinations) { playlist in
                        Button(playlist.name) {
                            add(to: playlist)
                        }
                    }
                }
            } label: {
                Label("添加到", systemImage: "text.badge.plus")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多歌曲操作")
        .accessibilityLabel("更多歌曲操作")
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var addDestinations: [Playlist] {
        library.eligibleDestinations(for: track, playlists: playlists)
    }

    private func toggleFavorite() {
        do {
            try library.toggleFavorite(track, in: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func add(to playlist: Playlist) {
        Task { @MainActor in
            do {
                try await library.add(track, to: playlist, in: modelContext)
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
#endif

