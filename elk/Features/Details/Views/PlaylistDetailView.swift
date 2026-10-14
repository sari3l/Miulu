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
#if os(iOS)
    @State private var musicSession: PlaylistAddSession?
    @State private var isAddingMusic = false
#endif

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
            let showsEmptyOverlay = !playlist.canAddTracks
#else
            let rowLayout: PlaylistTrackLayout? = layout
            let rowPresentation = TrackRowPresentation.standard
            let showsEmptyOverlay = true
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

#if os(iOS)
                if playlist.kind != .recentlyPlayed {
                    PlaylistAddMusicRow(isEnabled: playlist.canAddTracks) {
                        if musicSession?.playlist.localID != playlist.localID {
                            musicSession = PlaylistAddSession(playlist: playlist)
                        }
                        isAddingMusic = true
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.visible)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] + PlaylistTrackColumnMetrics.separatorLeadingInset }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] - PlaylistTrackColumnMetrics.separatorTrailingInset }
                }
#endif

                if !tracks.isEmpty {
                    TrackCollectionSummary(
                        trackCount: tracks.count,
                        totalDuration: presentation.totalDuration
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

#if os(iOS)
                if playlist.canAddTracks, let musicSession {
                    PlaylistSuggestionsView(session: musicSession)
                        .id(playlist.localID)
                        .padding(.horizontal, 20).padding(.vertical, 12)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
#endif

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
                if tracks.isEmpty, !isRefreshing, !isPreparing, showsEmptyOverlay {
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
#if os(iOS)
            .sheet(isPresented: $isAddingMusic) {
                if let musicSession { PlaylistAddMusicSheet(session: musicSession) }
            }
            .onChange(of: musicSession?.errorMessage) { _, message in
                guard !isAddingMusic, let message else { return }
                alertTitle = "无法更新歌单"
                errorMessage = message
                isShowingError = true
                musicSession?.errorMessage = nil
            }
#endif
            .librarySearch($playlistSearchText, prompt: "在播放列表中查找")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    MusicCollectionMenu(title: playlist.name, tracks: tracks, playlist: playlist, isReady: !isPreparing && !isRefreshing) {
                        playlistMenuItems(playlist)
                    }
                }
            }
            .task(id: sourceKey) { await presentation.load(playlistID: playlist.localID, context: modelContext) }
            .task(id: orderRequest) { await presentation.order(orderRequest) }
            .task(id: playlist.localID) {
#if os(iOS)
                if musicSession?.playlist.localID != playlist.localID {
                    musicSession = PlaylistAddSession(playlist: playlist)
                }
#endif
                guard playlist.ownership == .account,
                      playlist.lastSyncedAt == nil
                else { return }
                await refreshAccountPlaylist(playlist, forceRefresh: false)
            }
            .onDisappear {
#if os(iOS)
                if !isAddingMusic {
                    musicSession?.cancel()
                    player.stopAudition()
                }
#endif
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

    private func playlistMenuItems(_ playlist: LibraryPlaylistValue) -> [MusicMenuItem] {
        var items: [MusicMenuItem] = []
        if canEditMetadata(playlist) {
            items.append(.button("编辑", "pencil") { editingPlaylist = playlist })
        }
        items.append(.submenu("筛选", "line.3.horizontal.decrease", [
            .button("所有歌曲", favoritesOnly ? "" : "checkmark") { favoritesOnly = false },
            .button("仅收藏", favoritesOnly ? "checkmark" : "") { favoritesOnly = true }
        ]))
        items.append(.submenu("排序方式", "arrow.up.arrow.down", [
            .group("field", PlaylistTrackSortField.allCases.map { field in
                .button(field.title, sortField == field ? "checkmark" : "") { sortField = field }
            }),
            .group("direction", LibrarySortDirection.allCases.map { direction in
                .button(direction.title, sortDirection == direction ? "checkmark" : "") { sortDirection = direction }
            })
        ]))
        if playlist.ownership == .account {
            items.append(.button("刷新播放列表", "arrow.clockwise", disabled: isRefreshing) { refresh(playlist) })
        }
        if canDeletePlaylist(playlist) {
            items.append(.button("删除播放列表", "trash", destructive: true) { deletePlaylist(playlist) })
        }
        return items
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
