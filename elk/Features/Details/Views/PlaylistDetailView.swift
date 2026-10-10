import SwiftUI
import SwiftData

extension PlaylistTrackSortField: LibrarySortOption {
    var title: String {
        switch self {
        case .playlistOrder: "播放列表顺序"
        case .title: "标题"
        case .genre: "类型"
        case .year: "年份"
        case .artist: "艺人"
        case .album: "专辑"
        case .duration: "时长"
        }
    }
}

struct PlaylistDetailView: View {
    let localID: UUID
    let onPlaylistDeleted: (() -> Void)?

    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] {
        libraryRead.resolve(.playlist, id: localID).flatMap { libraryRead.playlistsByID[$0] }.map { [$0] } ?? []
    }
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var isRefreshing = false
    @State private var playlistSearchText = ""
    @State private var favoritesOnly = false
    @State private var sortField: PlaylistTrackSortField = .playlistOrder
    @State private var sortDirection: LibrarySortDirection = .ascending
    @State private var editingPlaylist: LibraryPlaylistValue?
    @State private var alertTitle = "操作失败"
    @State private var errorMessage = ""
    @State private var isShowingError = false
    @State private var detailHeaderHeight: CGFloat = 0
    @State private var presentation = PlaylistTrackPresentation()
    @State private var deletionTask: Task<Void, Never>?

    init(
        localID: UUID,
        onPlaylistDeleted: (() -> Void)? = nil
    ) {
        self.localID = localID
        self.onPlaylistDeleted = onPlaylistDeleted
    }

    var body: some View {
        Group {
        if let playlist = playlists.first {
            let sourceKey = presentation.sourceKey(playlistID: playlist.localID, context: modelContext)
            let isPreparing = !presentation.isCurrentSource(playlistID: playlist.localID, context: modelContext)
            let tracks = isPreparing ? [] : presentation.tracks
            let orderRequest = presentation.orderKey(query: playlistSearchText, favoritesOnly: favoritesOnly,
                field: sortField, descending: sortDirection == .descending)
            let visibleRows = isPreparing ? [] : presentation.visibleRows
            let visibleTracks = isPreparing ? [] : presentation.visibleTracks
            let layout = PlaylistTrackLayout(playlist: playlist)
#if os(iOS)
            let rowLayout: PlaylistTrackLayout? = nil
            let rowPresentation = TrackRowPresentation.compact
#else
            let rowLayout: PlaylistTrackLayout? = layout
            let rowPresentation = TrackRowPresentation.standard
#endif
            List {
                PlaylistDetailHeader(
                    playlist: playlist,
                    trackCount: max(tracks.count, playlist.remoteTrackCount),
                    hasTracks: !visibleTracks.isEmpty,
                    play: { play(visibleTracks, from: playlist) },
                    shuffle: { play(visibleTracks.shuffled(), from: playlist) }
                )
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { newHeight in
                        guard abs(newHeight - detailHeaderHeight) >= 1 else { return }
                        detailHeaderHeight = newHeight
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                if playlist.ownership == .account {
                    PlaylistSyncProgressEntry(playlistID: playlist.localID)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

#if os(macOS)
                if !visibleTracks.isEmpty || (tracks.isEmpty && (isRefreshing || isPreparing)) {
                    PlaylistTrackColumnHeader(layout: layout)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
#endif

                ForEach(visibleRows) { row in
                    Group {
                        TrackRow(
                            track: row.track,
                            index: row.number,
                            playbackQueue: visibleTracks,
                            currentPlaylist: playlist,
                            playlistEntry: row.entry,
                            playlistLayout: rowLayout,
                            presentation: rowPresentation
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .alignmentGuide(.listRowSeparatorLeading) { dimensions in
                            dimensions[.leading]
                                + PlaylistTrackColumnMetrics.separatorLeadingInset
                        }
                        .alignmentGuide(.listRowSeparatorTrailing) { dimensions in
                            dimensions[.trailing]
                                - PlaylistTrackColumnMetrics.separatorTrailingInset
                        }
                    }
                }

                if tracks.isEmpty, isRefreshing || isPreparing {
                    PlaylistTrackListSkeleton(layout: layout)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if !tracks.isEmpty {
                    TrackCollectionSummary(
                        trackCount: tracks.count,
                        totalDuration: presentation.totalDuration
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

                RelatedArtistsSection(
                    artists: isPreparing ? [] : presentation.relatedArtists
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(RelatedArtistsSection.backgroundColor)
            }
            .listStyle(.plain)
            .contentMargins(.horizontal, 0, for: .scrollContent)
            .overlay {
                if tracks.isEmpty, !isRefreshing, !isPreparing {
                    CenteredContentState(topInset: detailHeaderHeight) {
                        ContentUnavailableView {
                            Label("播放列表为空", systemImage: "music.note.list")
                        } description: {
                            if playlist.ownership == .account {
                                Text("刷新以载入这个账号播放列表的歌曲。")
                            }
                        }
                    }
                    .allowsHitTesting(false)
                } else if !tracks.isEmpty, visibleTracks.isEmpty {
                    CenteredContentState(topInset: detailHeaderHeight) {
                        ContentUnavailableView {
                            Label("没有找到歌曲", systemImage: "magnifyingglass")
                        } description: {
                            Text("当前播放列表中没有与“\(playlistSearchText)”匹配的歌曲。")
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .collectionDetailNavigationTitle(playlist.name)
            .librarySearch($playlistSearchText, prompt: "在播放列表中查找")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    LibraryFilterSortMenu(allTitle: "所有歌曲", favoritesOnly: $favoritesOnly,
                                          field: $sortField, direction: $sortDirection) {
                        Divider()
                        actionsMenu(playlist: playlist, tracks: visibleTracks, hasAnyTracks: !tracks.isEmpty)
                    }
                }
            }
            .task(id: sourceKey) { await presentation.load(playlistID: playlist.localID, context: modelContext) }
            .task(id: orderRequest) { await presentation.order(orderRequest) }
            .task(id: playlist.localID) {
                guard playlist.ownership == .account,
                      playlist.lastSyncedAt == nil
                else { return }
                await refreshAccountPlaylist(playlist, forceRefresh: false)
            }
            .onDisappear {
                // Deleting this playlist also removes this List. Let its own
                // completed delete deliver the navigation callback.
                if playlists.contains(where: { $0.localID == localID }) { deletionTask?.cancel() }
            }
            .onChange(of: localID) {
                deletionTask?.cancel()
                playlistSearchText = ""
                favoritesOnly = false
                sortField = .playlistOrder
                sortDirection = .ascending
            }
            .alert(alertTitle, isPresented: $isShowingError) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage)
            }
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
        } else {
            ContentUnavailableView("找不到播放列表", systemImage: "music.note.list")
        }
        }
        .sheet(item: $editingPlaylist) { draftTarget in
            EditLocalPlaylistSheet(playlist: draftTarget)
        }
    }

    private func play(_ tracks: [Track], from playlist: LibraryPlaylistValue) {
        guard let first = tracks.first else { return }
        player.play(
            first,
            in: tracks,
            context: modelContext,
            originPlaylist: playlist
        )
    }

    private func playNext(_ tracks: [Track], from playlist: LibraryPlaylistValue) {
        guard !tracks.isEmpty else { return }
        guard player.currentTrack != nil else {
            play(tracks, from: playlist)
            return
        }
        for track in tracks.reversed() {
            player.playNext(track, context: modelContext,
                preferredSource: PlaybackSourceContext.collection(playlist.source).preferredSource(for: track.source))
        }
    }

    private func actionsMenu(
        playlist: LibraryPlaylistValue,
        tracks: [Track],
        hasAnyTracks: Bool
    ) -> some View {
        Menu {
            if canEditMetadata(playlist) {
                Button("编辑…", systemImage: "pencil") {
                    editingPlaylist = playlist
                }
                Divider()
            }

            Button("下载", systemImage: "arrow.down") {
                presentDownloadNotice()
            }
            .disabled(!hasAnyTracks)

            Divider()

            Button("播放", systemImage: "play.fill") {
                play(tracks, from: playlist)
            }
            .disabled(tracks.isEmpty)

            Button("随机播放", systemImage: "shuffle") {
                play(tracks.shuffled(), from: playlist)
            }
            .disabled(tracks.isEmpty)

            Button("插播", systemImage: "text.line.first.and.arrowtriangle.forward") {
                playNext(tracks, from: playlist)
            }
            .disabled(tracks.isEmpty)

            Divider()

            Button(
                playlist.isFavorite ? "取消喜爱" : "喜爱",
                systemImage: playlist.isFavorite ? "star.slash" : "star"
            ) {
                toggleFavorite(playlist)
            }

            if playlist.ownership == .account {
                Divider()
                Button("刷新播放列表", systemImage: "arrow.clockwise") {
                    refresh(playlist)
                }
                .disabled(isRefreshing)
            }

            if canDeletePlaylist(playlist) {
                Divider()
                Button("删除播放列表", systemImage: "trash", role: .destructive) {
                    deletePlaylist(playlist)
                }
            }
        } label: {
            Label("播放列表操作", systemImage: "ellipsis")
        }
        .tint(.primary)
        .menuIndicator(.hidden)
        .help("更多播放列表操作")
        .accessibilityLabel("播放列表操作")
    }

    private func canEditMetadata(_ playlist: LibraryPlaylistValue) -> Bool {
        playlist.ownership == .local
            && playlist.kind == .playlist
            && !playlist.isSystemCollection
            && playlist.isEditable
    }

    private func canDeletePlaylist(_ playlist: LibraryPlaylistValue) -> Bool {
        canEditMetadata(playlist)
    }

    private func toggleFavorite(_ playlist: LibraryPlaylistValue) {
        Task { @MainActor in
            do {
                try await library.toggleFavorite(playlist, in: modelContext)
            } catch is CancellationError {
                return
            } catch {
                present(error, title: "无法更新播放列表")
            }
        }
    }

    private func deletePlaylist(_ playlist: LibraryPlaylistValue) {
        guard deletionTask == nil else { return }
        deletionTask = Task { @MainActor in
            defer { deletionTask = nil }
            do {
                try await library.deleteLocalPlaylist(playlist, in: modelContext)
                try Task.checkCancellation()
                if let onPlaylistDeleted {
                    onPlaylistDeleted()
                } else {
                    dismiss()
                }
            } catch is CancellationError {
                return
            } catch {
                present(error, title: "无法删除播放列表")
            }
        }
    }

    private func presentDownloadNotice() {
        alertTitle = "下载播放列表"
        errorMessage = "离线歌曲缓存尚未接入；当前不会伪装成已经下载。"
        isShowingError = true
    }

    private func refresh(_ playlist: LibraryPlaylistValue) {
        Task {
            await refreshAccountPlaylist(playlist, forceRefresh: true)
        }
    }

    private func refreshAccountPlaylist(
        _ playlist: LibraryPlaylistValue,
        forceRefresh: Bool
    ) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            try await library.refreshAccountPlaylist(
                playlist,
                context: modelContext,
                forceRefresh: forceRefresh
            )
        } catch {
            // The activity owns the visible failure state, including while
            // its sheet is open. Avoid a second alert over the progress sheet.
            if let activity = library.playlistSyncProgress.activities[playlist.localID],
               case .failed = activity.status { return }
            present(error, title: "无法载入播放列表")
        }
    }

    private func present(_ error: Error, title: String) {
        guard !(error is CancellationError) else { return }
        alertTitle = title
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

private struct PlaylistDetailHeader: View {
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    @Environment(\.appTheme) private var appTheme
    @Environment(\.modelContext) private var modelContext
    @State private var coverPresentation = PlaylistCardPresentation()

    let playlist: LibraryPlaylistValue
    let trackCount: Int
    let hasTracks: Bool
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        Group {
#if os(iOS)
        IOSPlaylistDetailHeader(
            title: playlist.name, subtitle: playlist.descriptionText,
            trackCount: trackCount, hasTracks: hasTracks,
            isFavoriteCollection: playlist.kind == .favorites,
            play: play, shuffle: shuffle
        ) {
            artwork
        }
#else
        CollectionDetailHeader(
            hasTracks: hasTracks,
            play: play,
            shuffle: shuffle
        ) {
            artwork
        } metadata: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Text(MusicDisplayText.simplified(playlist.name))
                        .font(.largeTitle.bold())
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)

                    if playlist.kind == .favorites {
                        Image(systemName: "star.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(appTheme.accentForeground)
                            .accessibilityHidden(true)
                    }
                }

                if !playlist.descriptionText.isEmpty {
                    Text(playlist.descriptionText)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                HStack(spacing: 10) {
                    Text("\(trackCount) 首")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
#endif
        }
        .task(id: coverPresentation.request(playlistID: playlist.localID, in: modelContext)) {
            await coverPresentation.load(playlistID: playlist.localID, in: modelContext)
        }
    }

    private var artworkCornerRadius: CGFloat {
#if os(iOS)
        12
#else
        10
#endif
    }

    @ViewBuilder
    private var artwork: some View {
        if playlist.kind == .favorites {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.quaternary)
                .overlay {
                    Image(systemName: "star.fill")
                        .font(.system(size: 96, weight: .bold))
                        .foregroundStyle(appTheme.accentForeground)
                }
        } else if playlist.kind == .recentlyPlayed {
            RecentlyPlayedArtwork(entries: playlist.orderedEntries(in: libraryRead))
        } else {
            ArtworkView(
                seed: playlist.coverSeed,
                url: playlist.pictureID ?? coverPresentation.artworkURL,
                cornerRadius: artworkCornerRadius,
                targetSize: 900
            )
        }
    }
}
