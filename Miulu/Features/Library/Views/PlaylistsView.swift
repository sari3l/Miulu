import SwiftUI
import SwiftData

struct PlaylistsView: View {
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] { libraryRead.playlistsByName }
    @State private var isCreatingPlaylist = false
    @State private var isSyncingAccounts = false
    @State private var favoritesOnly = false
    @State private var sort = LibraryPlaylistSort.title
    @State private var sortDirection = LibrarySortDirection.ascending
    @State private var searchText = ""
    @State private var errorMessage = ""
    @State private var isShowingError = false

    private let columns = [
        GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 20, alignment: .top)
    ]

    var body: some View {
        playlistContent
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
        .librarySearch($searchText, prompt: "在所有播放列表中查找")
        .toolbar {
#if os(iOS)
            ToolbarItem(placement: .topBarTrailing) {
                Button("新建播放列表", systemImage: "plus") { isCreatingPlaylist = true }
                    .accessibilityIdentifier("playlists-create")
            }
#endif
            ToolbarItem(placement: .primaryAction) {
                LibraryFilterSortMenu(allTitle: "所有播放列表", favoritesOnly: $favoritesOnly,
                                      field: $sort, direction: $sortDirection) {
                    Divider()
                    Button("新建播放列表", systemImage: "plus") { isCreatingPlaylist = true }
                    if !accounts.activeAccounts.isEmpty {
                        Button(isSyncingAccounts ? "正在刷新播放列表…" : "刷新账号播放列表", systemImage: "arrow.clockwise") {
                            syncAccounts()
                        }
                        .disabled(isSyncingAccounts)
                    }
                }
            }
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

    @ViewBuilder
    private var playlistContent: some View {
#if os(iOS)
        List(displayedPlaylists) { playlist in
            NavigationLink(value: Route.playlist(playlist.localID)) {
                LibraryPlaylistListRow(playlist: playlist)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
            .listRowSeparator(.hidden)
            .unhighlightedContextMenu { playlistActions(playlist) }
        }
        .listStyle(.plain)
#else
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                ForEach(displayedPlaylists) { playlist in
                    LibraryPlayablePlaylistCard(playlist: playlist)
                        .unhighlightedContextMenu { playlistActions(playlist) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
#endif
    }

    @ViewBuilder
    private func playlistActions(_ playlist: LibraryPlaylistValue) -> some View {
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
            startPlayback(playlist, shuffled: true)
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

    private var allPlaylists: [LibraryPlaylistValue] {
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

    private var displayedPlaylists: [LibraryPlaylistValue] {
        let candidates = allPlaylists.filter {
            (!favoritesOnly || $0.isFavorite) && (
                normalizedSearchText.isEmpty || MusicDisplayText.matches($0.name, query: normalizedSearchText)
            )
        }
        let rows = candidates.map { (playlist: $0, title: $0.name, date: $0.createdAt) }
        return rows.sorted { lhs, rhs in
            let comparison = sort == .title
                ? lhs.title.localizedStandardCompare(rhs.title)
                : libraryCompare(lhs.date, rhs.date)
            return comparison == .orderedSame
                ? lhs.playlist.localID.uuidString < rhs.playlist.localID.uuidString
                : sortDirection.includes(comparison)
        }.map(\.playlist)
    }

    private func canDelete(_ playlist: LibraryPlaylistValue) -> Bool {
        playlist.ownership == .local
            && playlist.kind == .playlist
            && !playlist.isSystemCollection
            && playlist.isEditable
    }

    @MainActor
    private func playbackAction(for playlist: LibraryPlaylistValue) {
        if isCurrent(playlist) {
            if !player.isPlaying, player.progress >= 0.999 {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
        } else {
            startPlayback(playlist)
        }
    }

    private func isCurrent(_ playlist: LibraryPlaylistValue) -> Bool {
        player.queueOriginPlaylistID == playlist.localID
    }

    private func startPlayback(_ playlist: LibraryPlaylistValue, shuffled: Bool = false) {
        let intent = player.beginPlaybackIntent()
        Task { await play(playlist, shuffled: shuffled, intent: intent) }
    }

    @MainActor
    private func play(_ playlist: LibraryPlaylistValue, shuffled: Bool, intent: PlaybackIntent) async {
        do {
            if playlist.ownership == .account,
               playlist.entryIDs.isEmpty
                || playlist.lastSyncedAt == nil {
                try await library.refreshAccountPlaylist(
                    playlist,
                    context: modelContext,
                    forceRefresh: true
                )
            }
            let snapshot = LibraryReadStore.shared(in: modelContext).snapshot
            guard let id = snapshot.resolve(.playlist, id: playlist.localID), let current = snapshot.playlistsByID[id] else { throw CancellationError() }
            let queue = current.orderedTracks(in: snapshot)
            guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else { return }
            let tracks = shuffled ? queue.shuffled() : queue
            guard let first = tracks.first else {
                throw MusicServiceError.streamUnavailable
            }
            player.play(
                first,
                in: tracks,
                context: modelContext,
                originPlaylist: playlist,
                playbackIntent: intent
            )
        } catch is CancellationError {
            return
        } catch {
            guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else { return }
            present(error)
        }
    }

    private func toggleFavorite(_ playlist: LibraryPlaylistValue) {
        Task { @MainActor in
            do {
                try await library.toggleFavorite(playlist, in: modelContext)
            } catch is CancellationError {
                return
            } catch {
                present(error)
            }
        }
    }

    private func delete(_ playlist: LibraryPlaylistValue) {
        Task { @MainActor in
            do {
                try await library.deleteLocalPlaylist(playlist, in: modelContext)
            } catch is CancellationError {
                return
            } catch {
                present(error)
            }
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

private enum LibraryPlaylistSort: LibrarySortOption {
    case title, createdAt
    var title: String { self == .title ? "标题" : "创建日期" }
}

#if os(iOS)
private struct LibraryPlaylistListRow: View {
    let playlist: LibraryPlaylistValue
    @Environment(\.modelContext) private var context
    @State private var presentation = PlaylistCardPresentation()

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(seed: playlist.coverSeed, url: playlist.pictureID ?? presentation.artworkURL,
                        cornerRadius: 6, targetSize: 64)
                .frame(width: 64, height: 64)
            Text(playlist.name)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .task(id: presentation.request(playlistID: playlist.localID, in: context)) {
            await presentation.load(playlistID: playlist.localID, in: context)
        }
    }
}
#endif
