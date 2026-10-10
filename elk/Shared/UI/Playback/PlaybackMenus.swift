import SwiftUI
import SwiftData
#if os(iOS)
import UIKit
#endif

struct PlaybackQualityMenu: View {
    @Environment(PlayerController.self) private var player
    var onPresentationChange: (Bool) -> Void = { _ in }

    var body: some View {
        Group {
            if player.isUsingYouTube {
                Text("AAC")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 24)
                    .help("YouTube Music 实验渠道暂不支持切换音质")
            } else {
#if os(iOS)
        IOSPlayerMenuButton(
            title: player.isSwitchingQuality ? "切换中" : menuTitle(for: player.preferredQuality),
            accessibilityTitle: "播放音质",
            onPresentationChange: onPresentationChange
        ) {
            UIMenu(children: PlaybackQuality.allCases.map { quality in
                UIAction(title: menuTitle(for: quality), state: player.preferredQuality == quality ? .on : .off) { _ in
                    player.selectPlaybackQuality(quality)
                }
            })
        }
        .frame(width: 68, height: 44)
        .background(.primary.opacity(0.14), in: .rect(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(.primary.opacity(0.5), lineWidth: 1)
        }
#else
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
#if os(iOS)
            .frame(minWidth: 48, minHeight: 44)
#else
            .frame(minWidth: 48, minHeight: 24)
#endif
            .background(.primary.opacity(0.14), in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(.primary.opacity(0.78), lineWidth: 1.5)
            }
        }
#endif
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
        if player.isUsingYouTube { return "YouTube Music AAC 音频" }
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
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] { libraryRead.playlistsByName }
    @State private var errorMessage = ""
    @State private var isShowingError = false

    let track: Track
    var onPresentationChange: (Bool) -> Void = { _ in }

    var body: some View {
        Group {
#if os(iOS)
        IOSPlayerMenuButton(
            symbol: "ellipsis",
            accessibilityTitle: "更多歌曲操作",
            onPresentationChange: onPresentationChange
        ) {
            UIMenu(children: [
                UIAction(title: player.isPlaying ? "暂停" : "播放", image: UIImage(systemName: player.isPlaying ? "pause.fill" : "play.fill")) { _ in
                    player.toggle()
                },
                UIAction(title: track.isFavorite ? "取消喜欢" : "喜欢", image: UIImage(systemName: track.isFavorite ? "heart.slash" : "heart")) { _ in
                    toggleFavorite()
                },
                UIMenu(title: "添加到", image: UIImage(systemName: "text.badge.plus"), children: destinationActions),
                UIMenu(
                    title: player.isSwitchingQuality ? "音质 · 切换中" : "音质 · \(player.preferredQuality.displayName)",
                    image: UIImage(systemName: "waveform"),
                    children: PlaybackQuality.allCases.map { quality in
                        UIAction(
                            title: quality.displayName,
                            attributes: player.isSwitchingQuality ? .disabled : [],
                            state: player.preferredQuality == quality ? .on : .off
                        ) { _ in player.selectPlaybackQuality(quality) }
                    }
                ),
            ])
        }
        .frame(width: 44, height: 44)
#else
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
#if os(iOS)
                .frame(width: 44, height: 44)
#else
                .frame(width: 28, height: 28)
#endif
                .contentShape(Rectangle())
        }
#endif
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

#if os(iOS)
    private var destinationActions: [UIMenuElement] {
        if addDestinations.isEmpty {
            return [UIAction(title: "没有可添加的歌单", attributes: .disabled) { _ in }]
        }
        return addDestinations.map { playlist in
            UIAction(title: playlist.name) { _ in add(to: playlist) }
        }
    }
#endif

    private var addDestinations: [LibraryPlaylistValue] {
        library.eligibleDestinations(for: track, playlists: playlists, snapshot: libraryRead)
    }

    private func toggleFavorite() {
        Task { @MainActor in
            do {
                try await library.toggleFavorite(track, in: modelContext)
            } catch is CancellationError {
                return
            } catch {
                present(error)
            }
        }
    }

    private func add(to playlist: LibraryPlaylistValue) {
        Task { @MainActor in
            do {
                try await library.add(track, to: playlist, in: modelContext)
            } catch is CancellationError {
                return
            } catch {
                present(error)
            }
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
