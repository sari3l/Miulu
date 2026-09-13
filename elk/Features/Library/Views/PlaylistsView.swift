import SwiftUI
import SwiftData

private enum PlaylistsFilter: String, CaseIterable, Identifiable {
    case all
    case favorites

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "所有播放列表"
        case .favorites: "仅喜爱"
        }
    }
}

struct PlaylistsView: View {
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var isCreatingPlaylist = false
    @State private var isSyncingAccounts = false
    @State private var filter: PlaylistsFilter = .all
    @State private var searchText = ""
    @State private var errorMessage = ""
    @State private var isShowingError = false

    private let columns = [
        GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 20, alignment: .top)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                ForEach(displayedPlaylists) { playlist in
                    LibraryPlayablePlaylistCard(playlist: playlist)
                    .unhighlightedContextMenu {
                        Button {
                            playbackAction(for: playlist)
                        } label: {
                            Label(
                                isCurrent(playlist) && player.isPlaying ? "暂停" : "播放",
                                systemImage: isCurrent(playlist) && player.isPlaying
                                    ? "pause.fill"
                                    : "play.fill"
                            )
                        }

                        Button {
                            Task { await play(playlist, shuffled: true) }
                        } label: {
                            Label("随机播放", systemImage: "shuffle")
                        }

                        Button(
                            playlist.isFavorite ? "取消喜爱" : "喜爱",
                            systemImage: playlist.isFavorite ? "star.slash" : "star"
                        ) {
                            toggleFavorite(playlist)
                        }

                        if canDelete(playlist) {
                            Divider()
                            Button("删除播放列表", systemImage: "trash", role: .destructive) {
                                delete(playlist)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .overlay {
            if allPlaylists.isEmpty {
                ContentUnavailableView(
                    "还没有播放列表",
                    systemImage: "music.note.list",
                    description: Text("本地和账号同步的播放列表会显示在这里。")
                )
            } else if displayedPlaylists.isEmpty {
                if !normalizedSearchText.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    ContentUnavailableView(
                        "没有喜爱列表",
                        systemImage: "star",
                        description: Text("将播放列表标记为喜爱后会显示在这里。")
                    )
                }
            }
        }
        .navigationTitle("播放列表")
        .toolbar {
#if os(macOS)
            ToolbarItem(placement: .principal) {
                Text("")
            }
            .hidden()
#endif

            ToolbarItem(placement: .primaryAction) {
                if !accounts.activeAccounts.isEmpty {
                    Button {
                        syncAccounts()
                    } label: {
                        if isSyncingAccounts {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("刷新账号播放列表", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isSyncingAccounts)
                }
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItem(placement: .primaryAction) {
                Button {
                    isCreatingPlaylist = true
                } label: {
                    Label("新建播放列表", systemImage: "plus")
                }
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItem(placement: .primaryAction) {
                PlaylistsFilterMenu(filter: $filter)
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItem(placement: .primaryAction) {
                ToolbarSearchField(
                    text: $searchText,
                    prompt: "在所有播放列表中查找",
                    clearAccessibilityLabel: "清除播放列表搜索"
                )
                .foregroundStyle(.primary)
                .tint(.primary)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .sheet(isPresented: $isCreatingPlaylist) {
            CreateLocalPlaylistSheet()
        }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var allPlaylists: [Playlist] {
        playlists
            .filter { playlist in
                playlist.ownership == .account
                    || (
                        playlist.ownership == .local
                            && playlist.kind == .playlist
                            && playlist.isEditable
                    )
            }
    }

    private var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedPlaylists: [Playlist] {
        let filtered = allPlaylists.filter { playlist in
            switch filter {
            case .all:
                true
            case .favorites:
                playlist.isFavorite
            }
        }

        guard !normalizedSearchText.isEmpty else { return filtered }
        return filtered.filter {
            $0.name.localizedCaseInsensitiveContains(normalizedSearchText)
        }
    }

    private func canDelete(_ playlist: Playlist) -> Bool {
        playlist.ownership == .local
            && playlist.kind == .playlist
            && !playlist.isSystemCollection
            && playlist.isEditable
    }

    @MainActor
    private func playbackAction(for playlist: Playlist) {
        if isCurrent(playlist) {
            if !player.isPlaying, player.progress >= 0.999 {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
        } else {
            Task { await play(playlist) }
        }
    }

    private func isCurrent(_ playlist: Playlist) -> Bool {
        player.queueOriginPlaylistID == playlist.localID
    }

    @MainActor
    private func play(_ playlist: Playlist, shuffled: Bool = false) async {
        do {
            if playlist.ownership == .account,
               playlist.orderedTracks.isEmpty || playlist.lastSyncedAt == nil {
                try await library.refreshAccountPlaylist(
                    playlist,
                    context: modelContext,
                    forceRefresh: true
                )
            }
            let tracks = shuffled
                ? playlist.orderedTracks.shuffled()
                : playlist.orderedTracks
            guard let first = tracks.first else {
                throw MusicServiceError.streamUnavailable
            }
            player.play(
                first,
                in: tracks,
                context: modelContext,
                originPlaylist: playlist
            )
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func toggleFavorite(_ playlist: Playlist) {
        do {
            try library.toggleFavorite(playlist, in: modelContext)
        } catch {
            present(error)
        }
    }

    private func delete(_ playlist: Playlist) {
        do {
            try library.deleteLocalPlaylist(playlist, in: modelContext)
        } catch {
            present(error)
        }
    }

    private func syncAccounts() {
        guard !isSyncingAccounts else { return }
        isSyncingAccounts = true
        Task {
            defer { isSyncingAccounts = false }
            do {
                try await library.syncAccountPlaylists(
                    accounts: accounts.activeAccounts,
                    context: modelContext,
                    forceRefresh: true
                )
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

private struct PlaylistsFilterMenu: View {
    @Binding var filter: PlaylistsFilter

    var body: some View {
        Menu {
            ForEach(PlaylistsFilter.allCases) { option in
                Button {
                    filter = option
                } label: {
                    if filter == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            Label("筛选播放列表", systemImage: "line.3.horizontal.decrease")
        }
        .tint(.primary)
        .menuIndicator(.hidden)
        .help("筛选播放列表")
        .accessibilityLabel("筛选播放列表")
        .accessibilityValue(filter.title)
    }
}
