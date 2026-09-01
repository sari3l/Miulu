import SwiftUI
import SwiftData

struct AlbumDetailView: View {
    let localID: UUID
    @Query private var albums: [Album]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme

    init(localID: UUID) {
        self.localID = localID
        let id = localID
        _albums = Query(filter: #Predicate<Album> { $0.localID == id })
    }

    var body: some View {
        if let album = albums.first {
            let tracks = album.orderedTracks
            let layout = PlaylistTrackLayout(content: .album, ownership: .local)
            List {
                CollectionDetailHeader(
                    hasTracks: !tracks.isEmpty,
                    play: { play(tracks) },
                    shuffle: { play(tracks.shuffled()) }
                ) {
                    ArtworkView(
                        seed: albumArtworkSeed(album),
                        url: album.pictureID,
                        cornerRadius: 10,
                        targetSize: 900
                    )
                } metadata: {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(album.name)
                            .font(.largeTitle.weight(.bold))
                            .lineLimit(2)

                        if let artist = album.artist {
                            NavigationLink(value: Route.artist(artist.localID)) {
                                Text(album.artistName)
                                    .font(.title3)
                                    .foregroundStyle(appTheme.accentText(in: colorScheme))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(album.artistName)
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 10) {
                            SourceBadge(source: album.source)

                            Text("\(tracks.count) 首")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            let details = [album.genreName, album.yearText]
                                .filter { !$0.isEmpty }
                                .joined(separator: " · ")
                            if !details.isEmpty {
                                Text(details)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                if !tracks.isEmpty {
                    PlaylistTrackColumnHeader(layout: layout)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                ForEach(Array(tracks.enumerated()), id: \.element.localID) { index, track in
                    TrackRow(
                        track: track,
                        index: index + 1,
                        playbackQueue: tracks,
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

                if tracks.isEmpty {
                    ContentUnavailableView(
                        "专辑为空",
                        systemImage: "music.note.list",
                        description: Text("这张专辑暂时没有歌曲。")
                    )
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
            .navigationTitle(album.name)
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
        } else {
            ContentUnavailableView("找不到专辑", systemImage: "square.stack")
        }
    }

    private func play(_ tracks: [Track]) {
        guard let first = tracks.first else { return }
        player.play(first, in: tracks, context: modelContext)
    }
}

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

                if tracks.isEmpty {
                    if isRefreshing {
                        PlaylistTrackListSkeleton(layout: layout)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } else {
                        ContentUnavailableView {
                            Label("播放列表为空", systemImage: "music.note.list")
                        } description: {
                            if playlist.ownership == .account {
                                Text("刷新以载入这个账号播放列表的歌曲。")
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                } else if visibleTracks.isEmpty {
                    ContentUnavailableView {
                        Label("没有找到歌曲", systemImage: "magnifyingglass")
                    } description: {
                        Text("当前播放列表中没有与“\(playlistSearchText)”匹配的歌曲。")
                    }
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
                    PlaylistSearchToolbarField(text: $playlistSearchText)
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

private struct PlaylistSearchToolbarField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField("在播放列表中查找", text: $text)
                .textFieldStyle(.plain)

            Button {
                text = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(text.isEmpty ? 0 : 1)
            .allowsHitTesting(!text.isEmpty)
            .accessibilityHidden(text.isEmpty)
            .accessibilityLabel("清除播放列表搜索")
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 9)
        .frame(width: 220, height: 28)
        .background(.regularMaterial, in: Capsule())
        .tint(.primary)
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

struct ArtistDetailView: View {
    let localID: UUID
    @Query private var artists: [Artist]

    init(localID: UUID) {
        self.localID = localID
        let id = localID
        _artists = Query(filter: #Predicate<Artist> { $0.localID == id })
    }

    var body: some View {
        if let artist = artists.first {
            let artistTracks = artist.tracks.sorted {
                if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            let artistAlbums = artist.albums.sorted {
                let leftDate = $0.releaseDate ?? .distantPast
                let rightDate = $1.releaseDate ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            let songsDestination: Route = artist.source == .mock
                ? .librarySongs
                : .catalogSongs(
                    CatalogQueryRoute(query: artist.name, source: artist.source)
                )
            let albumsDestination: Route = artist.source == .mock
                ? .libraryAlbums
                : .catalogAlbums(
                    CatalogQueryRoute(query: artist.name, source: artist.source)
                )
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    ArtistHeroHeader(
                        name: artist.name,
                        artworkSeed: artistArtworkSeed(artist),
                        artworkURL: artist.pictureID,
                        sourceName: artist.source == .mock ? nil : artist.source.displayName,
                        tracks: artistTracks,
                        remoteTracks: []
                    )

                    if !artist.bio.isEmpty {
                        Text(artist.bio)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 20)
                    }

                    LocalTopTracksSection(
                        title: "歌曲排行",
                        tracks: Array(artistTracks.prefix(24)),
                        destination: songsDestination
                    )

                    LocalAlbumGridSection(
                        title: "代表专辑",
                        albums: Array(artistAlbums.prefix(4))
                    )

                    Shelf(
                        title: "专辑",
                        items: artistAlbums,
                        minimumCardWidth: 180,
                        maximumVisibleCards: 5,
                        showsTitleChevron: true,
                        titleRoute: albumsDestination
                    ) { album in
                        NavigationLink(value: Route.album(album.localID)) {
                            MediaCard(
                                title: album.name,
                                subtitle: album.yearText,
                                seed: albumArtworkSeed(album),
                                url: album.pictureID
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    RelatedArtistsSection(
                        title: "合作艺人",
                        artists: RelatedArtistItem.localArtists(in: artistTracks)
                            .filter {
                                $0.name.compare(
                                    artist.name,
                                    options: [.caseInsensitive, .diacriticInsensitive]
                                ) != .orderedSame
                            }
                    )
                    .background(RelatedArtistsSection.backgroundColor)
                }
#if os(macOS)
                .padding(.bottom, 18)
#else
                .padding(.vertical, 18)
#endif
            }
#if os(macOS)
            .ignoresSafeArea(.container, edges: .top)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
#endif
            .navigationTitle(artist.name)
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
        } else {
            ContentUnavailableView("找不到艺人", systemImage: "music.mic")
        }
    }
}

struct GenreDetailView: View {
    let localID: UUID
    @Query private var genres: [Genre]
    @Query private var tracks: [Track]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    init(localID: UUID) {
        self.localID = localID
        let id = localID
        _genres = Query(filter: #Predicate<Genre> { $0.localID == id })
        _tracks = Query(
            filter: #Predicate<Track> { $0.isInLibrary == true },
            sort: \Track.name
        )
    }

    var body: some View {
        if let genre = genres.first {
            let matchedTracks = tracks.filter {
                $0.genreName == genre.name
                    || $0.name.contains(genre.name)
                    || ($0.album?.name.contains(genre.name) ?? false)
            }
            let queue = matchedTracks.isEmpty ? tracks : matchedTracks
            List {
                ArtworkView(
                    seed: genre.artworkSeed,
                    hexColors: genre.colors,
                    cornerRadius: 14,
                    showsNote: false
                )
                .frame(height: 160)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)

                PlayShuffleButtons {
                    if let first = queue.first {
                        player.play(first, in: queue, context: modelContext)
                    }
                } shuffle: {
                    let shuffled = queue.shuffled()
                    if let first = shuffled.first {
                        player.play(first, in: shuffled, context: modelContext)
                    }
                }
                .listRowSeparator(.hidden)

                ForEach(queue.prefix(30)) { track in
                    TrackRow(track: track, playbackQueue: queue)
                }
            }
            .listStyle(.plain)
            .navigationTitle(genre.name)
        } else {
            ContentUnavailableView("找不到分类", systemImage: "square.grid.2x2")
        }
    }
}
