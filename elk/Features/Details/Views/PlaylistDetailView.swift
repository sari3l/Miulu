import SwiftUI
import SwiftData

private enum PlaylistSortField: String, CaseIterable, Identifiable {
    case playlistOrder
    case title
    case genre
    case year
    case artist
    case album
    case duration

    var id: Self { self }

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

private enum PlaylistSortDirection: String, CaseIterable, Identifiable {
    case ascending
    case descending

    var id: Self { self }

    var title: String {
        switch self {
        case .ascending: "升序"
        case .descending: "降序"
        }
    }
}

struct PlaylistDetailView: View {
    let localID: UUID
    let onPlaylistDeleted: (() -> Void)?

    @Query private var playlists: [Playlist]
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var isRefreshing = false
    @State private var playlistSearchText = ""
    @State private var sortField: PlaylistSortField = .playlistOrder
    @State private var sortDirection: PlaylistSortDirection = .ascending
    @State private var isEditingPlaylist = false
    @State private var alertTitle = "操作失败"
    @State private var errorMessage = ""
    @State private var isShowingError = false
    @State private var detailHeaderHeight: CGFloat = 0

    init(
        localID: UUID,
        onPlaylistDeleted: (() -> Void)? = nil
    ) {
        self.localID = localID
        self.onPlaylistDeleted = onPlaylistDeleted
        let id = localID
        _playlists = Query(filter: #Predicate<Playlist> { $0.localID == id })
    }

    var body: some View {
        if let playlist = playlists.first {
            let tracks = playlist.orderedTracks
            let visibleEntries = displayedEntries(in: playlist)
            let visibleTracks = visibleEntries.compactMap(\.track)
            let layout = PlaylistTrackLayout(playlist: playlist)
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

                if !visibleTracks.isEmpty || (tracks.isEmpty && isRefreshing) {
                    PlaylistTrackColumnHeader(layout: layout)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

                ForEach(Array(visibleEntries.enumerated()), id: \.element.localID) { index, entry in
                    if let track = entry.track {
                        TrackRow(
                            track: track,
                            index: index + 1,
                            playbackQueue: visibleTracks,
                            currentPlaylist: playlist,
                            playlistEntry: entry,
                            playlistLayout: layout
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

                if tracks.isEmpty, isRefreshing {
                    PlaylistTrackListSkeleton(layout: layout)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if !tracks.isEmpty {
                    TrackCollectionSummary(
                        trackCount: tracks.count,
                        totalDuration: tracks.reduce(0) {
                            $0 + max(0, $1.duration)
                        }
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

                RelatedArtistsSection(
                    artists: RelatedArtistItem.localArtists(in: tracks)
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(RelatedArtistsSection.backgroundColor)
            }
            .listStyle(.plain)
            .contentMargins(.horizontal, 0, for: .scrollContent)
            .overlay {
                if tracks.isEmpty, !isRefreshing {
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
            .navigationTitle(playlist.name)
            .toolbar {
#if os(macOS)
                ToolbarItem(placement: .principal) {
                    Text("")
                }
                .hidden()
#endif

                ToolbarItemGroup(placement: .primaryAction) {
                    downloadButton(hasTracks: !tracks.isEmpty)
                    actionsMenu(
                        playlist: playlist,
                        tracks: visibleTracks,
                        hasAnyTracks: !tracks.isEmpty
                    )
                }

                ToolbarSpacer(.fixed, placement: .primaryAction)

                ToolbarItem(placement: .primaryAction) {
                    PlaylistSortMenu(
                        field: $sortField,
                        direction: $sortDirection
                    )
                }

                ToolbarSpacer(.fixed, placement: .primaryAction)

                ToolbarItem(placement: .primaryAction) {
                    ToolbarSearchField(
                        text: $playlistSearchText,
                        prompt: "在播放列表中查找",
                        clearAccessibilityLabel: "清除播放列表搜索"
                    )
                    .foregroundStyle(.primary)
                    .tint(.primary)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .task(id: playlist.localID) {
                guard playlist.ownership == .account,
                      playlist.lastSyncedAt == nil
                else { return }
                await refreshAccountPlaylist(playlist, forceRefresh: false)
            }
            .onChange(of: localID) {
                playlistSearchText = ""
                sortField = .playlistOrder
                sortDirection = .ascending
            }
            .sheet(isPresented: $isEditingPlaylist) {
                EditLocalPlaylistSheet(playlist: playlist)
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

    private func play(_ tracks: [Track], from playlist: Playlist) {
        guard let first = tracks.first else { return }
        player.play(
            first,
            in: tracks,
            context: modelContext,
            originPlaylist: playlist
        )
    }

    private func playNext(_ tracks: [Track], from playlist: Playlist) {
        guard !tracks.isEmpty else { return }
        guard player.currentTrack != nil else {
            play(tracks, from: playlist)
            return
        }
        for track in tracks.reversed() {
            player.playNext(track, context: modelContext)
        }
    }

    private func displayedEntries(in playlist: Playlist) -> [PlaylistEntry] {
        let query = playlistSearchText.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let filtered = playlist.orderedEntries.filter { entry in
            guard let track = entry.track else { return false }
            guard !query.isEmpty else { return true }
            return [
                track.name,
                track.artistName,
                track.albumName,
                track.genreName,
                track.source.displayName,
            ].contains { value in
                value.localizedCaseInsensitiveContains(query)
            }
        }

        return filtered.sorted { lhs, rhs in
            let comparison = compare(lhs, rhs)
            if comparison == .orderedSame {
                return lhs.position < rhs.position
            }
            switch sortDirection {
            case .ascending:
                return comparison == .orderedAscending
            case .descending:
                return comparison == .orderedDescending
            }
        }
    }

    private func compare(
        _ lhs: PlaylistEntry,
        _ rhs: PlaylistEntry
    ) -> ComparisonResult {
        guard let left = lhs.track, let right = rhs.track else {
            return lhs.track == nil && rhs.track == nil
                ? .orderedSame
                : (lhs.track == nil ? .orderedDescending : .orderedAscending)
        }

        switch sortField {
        case .playlistOrder:
            return compare(lhs.position, rhs.position)
        case .title:
            return compare(left.name, right.name)
        case .genre:
            return compare(left.genreName, right.genreName)
        case .year:
            return compare(
                left.album?.releaseDate ?? .distantPast,
                right.album?.releaseDate ?? .distantPast
            )
        case .artist:
            return compare(left.artistName, right.artistName)
        case .album:
            return compare(left.albumName, right.albumName)
        case .duration:
            return compare(left.duration, right.duration)
        }
    }

    private func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        lhs.compare(
            rhs,
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
    }

    private func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }

    private func downloadButton(hasTracks: Bool) -> some View {
        Button {
            presentDownloadNotice()
        } label: {
            Label("下载播放列表", systemImage: "arrow.down")
        }
        .disabled(!hasTracks)
        .tint(.primary)
        .help("下载播放列表")
    }

    private func actionsMenu(
        playlist: Playlist,
        tracks: [Track],
        hasAnyTracks: Bool
    ) -> some View {
        Menu {
            if canEditMetadata(playlist) {
                Button("编辑…", systemImage: "pencil") {
                    isEditingPlaylist = true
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
            Label("更多播放列表操作", systemImage: "ellipsis")
        }
        .tint(.primary)
        .menuIndicator(.hidden)
        .help("更多播放列表操作")
        .accessibilityLabel("更多播放列表操作")
    }

    private func canEditMetadata(_ playlist: Playlist) -> Bool {
        playlist.ownership == .local
            && playlist.kind == .playlist
            && !playlist.isSystemCollection
            && playlist.isEditable
    }

    private func canDeletePlaylist(_ playlist: Playlist) -> Bool {
        canEditMetadata(playlist)
    }

    private func toggleFavorite(_ playlist: Playlist) {
        do {
            try library.toggleFavorite(playlist, in: modelContext)
        } catch {
            modelContext.rollback()
            present(error, title: "无法更新播放列表")
        }
    }

    private func deletePlaylist(_ playlist: Playlist) {
        do {
            try library.deleteLocalPlaylist(playlist, in: modelContext)
            if let onPlaylistDeleted {
                onPlaylistDeleted()
            } else {
                dismiss()
            }
        } catch {
            modelContext.rollback()
            present(error, title: "无法删除播放列表")
        }
    }

    private func presentDownloadNotice() {
        alertTitle = "下载播放列表"
        errorMessage = "离线歌曲缓存尚未接入；当前不会伪装成已经下载。"
        isShowingError = true
    }

    private func refresh(_ playlist: Playlist) {
        Task {
            await refreshAccountPlaylist(playlist, forceRefresh: true)
        }
    }

    private func refreshAccountPlaylist(
        _ playlist: Playlist,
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
            present(error, title: "无法载入播放列表")
        }
    }

    private func present(_ error: Error, title: String) {
        alertTitle = title
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

private struct PlaylistSortMenu: View {
    @Binding var field: PlaylistSortField
    @Binding var direction: PlaylistSortDirection

    var body: some View {
        Menu {
            ForEach(PlaylistSortField.allCases) { option in
                Button {
                    field = option
                } label: {
                    if field == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }

            Divider()

            ForEach(PlaylistSortDirection.allCases) { option in
                Button {
                    direction = option
                } label: {
                    if direction == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            Label("排序", systemImage: "line.3.horizontal.decrease")
        }
        .tint(.primary)
        .menuIndicator(.hidden)
        .help("排序播放列表")
        .accessibilityLabel("排序播放列表")
        .accessibilityValue("\(field.title)，\(direction.title)")
    }
}

private struct PlaylistDetailHeader: View {
    @Environment(\.appTheme) private var appTheme

    let playlist: Playlist
    let trackCount: Int
    let hasTracks: Bool
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        CollectionDetailHeader(
            hasTracks: hasTracks,
            play: play,
            shuffle: shuffle
        ) {
            artwork
        } metadata: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Text(playlist.name)
                        .font(.largeTitle.weight(.bold))
                        .lineLimit(2)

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
                    if playlist.ownership == .account {
                        SourceBadge(source: playlist.source)
                    } else if playlist.kind == .playlist && !playlist.isSystemCollection {
                        Label("可混合音乐来源", systemImage: "square.stack.3d.up")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Text("\(trackCount) 首")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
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
        } else {
            ArtworkView(
                seed: playlist.coverSeed,
                url: playlist.pictureID,
                cornerRadius: 10,
                targetSize: 900
            )
        }
    }
}
