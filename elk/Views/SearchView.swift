import SwiftData
import SwiftUI

struct SearchView: View {
    @Environment(SearchState.self) private var search

    var body: some View {
        @Bindable var search = search

        ScrollView {
            if let source = search.activeSource {
                if query.isEmpty {
                    SourceSearchPrompt(
                        source: source
                    )
                } else {
                    SearchResultsContent(
                        query: query,
                        source: source,
                        remoteResults: search.remoteResults,
                        isLoading: search.isLoading
                    )
                }
            }
        }
        .navigationTitle("搜索")
#if !os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            if search.showsSourceSwitcher {
                HStack {
                    Spacer(minLength: 0)
                    SearchSourceSwitcher(
                        selection: $search.selectedSource,
                        sources: search.availableSources
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
#endif
        .task(id: search.loadRequest) {
            await search.refreshRemoteResults()
        }
    }

    private var query: String {
        search.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct SearchSourceSwitcher: View {
    @Binding var selection: CatalogSource?
    let sources: [CatalogSource]

    var body: some View {
        Picker("音乐来源", selection: $selection) {
            ForEach(sources) { source in
                Text(source.displayName)
                    .tag(source as CatalogSource?)
            }
        }
        .pickerStyle(.palette)
        .labelsHidden()
        .accessibilityLabel("搜索音乐来源")
        .glassEffect()
    }
}

private struct SourceSearchPrompt: View {
    let source: CatalogSource

    var body: some View {
        ContentUnavailableView(
            "搜索\(source.displayName)",
            systemImage: source.systemImage,
            description: Text("在搜索框中输入歌曲、艺人或歌词关键词")
        )
        .frame(maxWidth: .infinity, minHeight: 360)
    }
}

private struct SearchResultsContent: View {
    let query: String
    let source: CatalogSource
    let remoteResults: [SourceSearchResult]
    let isLoading: Bool

    @Query(sort: \Playlist.name) private var playlists: [Playlist]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 32) {
            if isLoading, result == nil {
                SearchLoadingSkeleton()
            } else if isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在搜索\(source.displayName)…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let result {
                if let errorMessage = result.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else if hasRemoteContent {
                    if !bestResults.isEmpty { bestResultsSection }
                    if !artists.isEmpty { artistsSection }
                    if !albums.isEmpty { albumsSection }
                    if !result.tracks.isEmpty { songsSection(result.tracks) }
                }
            }

            if !matchingPlaylists.isEmpty {
                relatedPlaylistsSection
            }

            if showsEmptyState {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, minHeight: 280)
            }

            Text("搜索与播放由当前所选音乐服务提供")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 8)
        }
        .padding(24)
        .task(id: artworkPrefetchID) {
            if !artworkPrefetchRequests.isEmpty {
                await PyncmdArtworkCache.shared.prefetch(
                    artworkPrefetchRequests,
                    maxConcurrent: 3
                )
            }
            if !remoteArtworkPrefetchURLs.isEmpty {
                await RemoteArtworkCache.shared.prefetch(
                    remoteArtworkPrefetchURLs,
                    maxConcurrent: 3
                )
            }
        }
    }

    private var result: SourceSearchResult? {
        remoteResults.first { $0.source == source }
    }

    private var hasRemoteContent: Bool {
        guard let result else { return false }
        return !result.tracks.isEmpty || !result.artists.isEmpty || !result.albums.isEmpty
    }

    private var showsEmptyState: Bool {
        guard !isLoading else { return false }
        return !hasRemoteContent && matchingPlaylists.isEmpty && result?.errorMessage == nil
    }

    private var artists: [MusicArtistSnapshot] {
        guard let result else { return [] }
        return stableUnique(result.artists + result.tracks.flatMap(\.artistSnapshots))
    }

    private var albums: [MusicAlbumSnapshot] {
        guard let result else { return [] }
        return stableUnique(result.albums + result.tracks.compactMap(\.albumSnapshot))
    }

    private var bestResults: [BestSearchResult] {
        guard let result else { return [] }
        var groups: [[BestSearchResult]] = [
            artists.prefix(2).map(BestSearchResult.artist),
            result.tracks.prefix(4).map(BestSearchResult.track),
            albums.prefix(2).map(BestSearchResult.album),
        ]
        var combined: [BestSearchResult] = []
        while combined.count < 8, groups.contains(where: { !$0.isEmpty }) {
            for index in groups.indices where !groups[index].isEmpty {
                combined.append(groups[index].removeFirst())
                if combined.count == 8 { break }
            }
        }
        return combined
    }

    private var route: CatalogQueryRoute {
        CatalogQueryRoute(query: query, source: source)
    }

    private var bestResultsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最佳结果")
                .font(.title2.weight(.bold))

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4),
                spacing: 12
            ) {
                ForEach(bestResults) { item in
                    BestSearchResultControl(
                        item: item,
                        sourceTracks: result?.tracks ?? []
                    )
                }
            }
        }
    }

    private var artistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("艺人")
                .font(.title2.weight(.bold))

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(artists) { artist in
                        NavigationLink(value: Route.catalogArtist(artist)) {
                            ArtistSearchCard(artist: artist)
                                .containerRelativeFrame(
                                    .horizontal,
                                    count: visibleArtistCount,
                                    span: 1,
                                    spacing: 16
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private var albumsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: Route.catalogAlbums(route)) {
                SearchSectionTitle(title: "专辑")
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(albums) { album in
                        NavigationLink(value: Route.catalogAlbum(album)) {
                            MediaCard(
                                title: album.title,
                                subtitle: album.artistNames.joined(separator: " / "),
                                seed: String(describing: album.id),
                                url: album.artworkURL
                            )
                            .containerRelativeFrame(
                                .horizontal,
                                count: visibleAlbumCount,
                                span: 1,
                                spacing: 16
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private func songsSection(_ tracks: [MusicTrackSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: Route.catalogSongs(route)) {
                SearchSectionTitle(title: "歌曲")
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(62), spacing: 0), count: 3),
                    spacing: 24
                ) {
                    ForEach(tracks.prefix(15)) { track in
                        RemoteTrackRow(result: track)
                            .containerRelativeFrame(
                                .horizontal,
                                count: visibleSongColumnCount,
                                span: 1,
                                spacing: 24
                            )
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private var relatedPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("相关播放列表")
                .font(.title2.weight(.bold))

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(matchingPlaylists) { playlist in
                        NavigationLink(value: Route.playlist(playlist.localID)) {
                            SearchPlaylistCard(playlist: playlist)
                                .containerRelativeFrame(
                                    .horizontal,
                                    count: visibleAlbumCount,
                                    span: 1,
                                    spacing: 16
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private var matchingPlaylists: [Playlist] {
        playlists.filter { playlist in
            guard playlist.kind == .playlist else { return false }
            return playlist.name.localizedCaseInsensitiveContains(query)
                || playlist.descriptionText.localizedCaseInsensitiveContains(query)
                || playlist.orderedTracks.contains { track in
                    track.name.localizedCaseInsensitiveContains(query)
                        || track.artistName.localizedCaseInsensitiveContains(query)
                        || track.albumName.localizedCaseInsensitiveContains(query)
                }
        }
    }

    private var visibleArtistCount: Int {
#if os(macOS)
        8
#else
        3
#endif
    }

    private var visibleAlbumCount: Int {
#if os(macOS)
        5
#else
        2
#endif
    }

    private var visibleSongColumnCount: Int {
#if os(macOS)
        3
#else
        1
#endif
    }

    private var artworkPrefetchID: [String] {
        artworkPrefetchReferences
    }

    private var artworkPrefetchReferences: [String] {
        guard let result else { return [] }
        var seen = Set<String>()
        return (
            result.tracks.compactMap(\.artworkReference)
                + result.artists.compactMap(\.artworkURL)
                + result.albums.compactMap(\.artworkURL)
        ).filter { seen.insert($0).inserted }
    }

    private var artworkPrefetchRequests: [PyncmdArtworkRequest] {
        artworkPrefetchReferences.compactMap(PyncmdArtworkRequest.init(reference:))
    }

    private var remoteArtworkPrefetchURLs: [URL] {
        artworkPrefetchReferences.compactMap { reference in
            guard PyncmdArtworkRequest(reference: reference) == nil,
                  let url = URL(string: reference)
            else { return nil }
            return url
        }
    }
}

private struct SearchLoadingSkeleton: View {
    var body: some View {
        SkeletonLoadingGroup {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 12) {
                    SkeletonBlock(cornerRadius: 5, isAnimated: false)
                        .frame(width: 118, height: 24)

                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: 12),
                            count: 4
                        ),
                        spacing: 12
                    ) {
                        ForEach(0..<8, id: \.self) { _ in
                            HStack(spacing: 12) {
                                SkeletonBlock(cornerRadius: 6)
                                    .frame(width: 52, height: 52)
                                VStack(alignment: .leading, spacing: 7) {
                                    SkeletonBlock(cornerRadius: 4, isAnimated: false)
                                        .frame(maxWidth: 120, minHeight: 12, maxHeight: 12)
                                    SkeletonBlock(cornerRadius: 3, isAnimated: false)
                                        .frame(maxWidth: 80, minHeight: 9, maxHeight: 9)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78)
                            .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 10))
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    SkeletonBlock(cornerRadius: 5, isAnimated: false)
                        .frame(width: 76, height: 24)
                    TrackListSkeleton(rowCount: 4)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在搜索")
    }
}

private enum BestSearchResult: Identifiable {
    case artist(MusicArtistSnapshot)
    case track(MusicTrackSnapshot)
    case album(MusicAlbumSnapshot)

    var id: String {
        switch self {
        case .artist(let artist):
            "artist:\(String(describing: artist.id))"
        case .track(let track):
            "track:\(track.id)"
        case .album(let album):
            "album:\(String(describing: album.id))"
        }
    }
}

private struct BestSearchResultControl: View {
    private enum FocusedControl: Hashable {
        case primary
        case playback
        case actions
    }

    let item: BestSearchResult
    let sourceTracks: [MusicTrackSnapshot]

    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(\.modelContext) private var modelContext
    @State private var isHovering = false
    @State private var isLoadingPlayback = false
    @State private var isShowingError = false
    @State private var errorMessage = ""
    @FocusState private var focusedControl: FocusedControl?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            label
                .accessibilityHidden(true)

            mainControl
                .focused($focusedControl, equals: .primary)

            if supportsPlayback {
                artworkPlaybackButton
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .leading
                    )
                    .padding(.leading, 12)
            }

            actionsMenuButton
                .padding(8)
        }
        .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78)
        .contentShape(.rect(cornerRadius: 10))
        .onHover { isHovering = $0 }
        .contextMenu { menuActions }
        .buttonStyle(.plain)
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    @ViewBuilder
    private var mainControl: some View {
        switch item {
        case .artist(let artist):
            NavigationLink(value: Route.catalogArtist(artist)) {
                mainControlHitArea
            }
            .accessibilityLabel("查看艺人\(artist.name)")
            .accessibilityHint("打开艺人详情")
        case .track:
            Button(action: playbackAction) {
                mainControlHitArea
            }
            .accessibilityLabel(playbackAccessibilityLabel)
            .accessibilityValue(playbackAccessibilityValue)
            .accessibilityHint(isCurrent ? "切换播放状态" : "播放歌曲")
        case .album(let album):
            NavigationLink(value: Route.catalogAlbum(album)) {
                mainControlHitArea
            }
            .accessibilityLabel("查看专辑\(album.title)")
            .accessibilityHint("打开专辑详情")
        }
    }

    private var mainControlHitArea: some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78)
            .contentShape(.rect(cornerRadius: 10))
    }

    private var label: some View {
        HStack(spacing: 12) {
            artwork
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 24)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78)
        .background(.quaternary.opacity(0.7), in: .rect(cornerRadius: 10))
    }

    @ViewBuilder
    private var artwork: some View {
        switch item {
        case .artist(let artist):
            ArtworkView(
                seed: String(describing: artist.id),
                url: artist.artworkURL,
                cornerRadius: 26,
                targetSize: 52
            )
            .frame(width: 52, height: 52)
        case .track(let track):
            ArtworkView(
                seed: track.id,
                url: track.artworkReference,
                cornerRadius: 0,
                targetSize: 52
            )
            .frame(width: 52, height: 52)
            .overlay { playbackArtworkOverlay }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: 6))
        case .album(let album):
            ArtworkView(
                seed: String(describing: album.id),
                url: album.artworkURL,
                cornerRadius: 0,
                targetSize: 52
            )
            .frame(width: 52, height: 52)
            .overlay { playbackArtworkOverlay }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: 6))
        }
    }

    private var playbackArtworkOverlay: some View {
        ZStack {
            if isCurrent || showsControls {
                Color.black.opacity(showsControls ? 0.38 : 0.24)
            }

            if isCurrent, !showsControls {
                BestResultPlaybackIndicator(isPlaying: player.isPlaying)
                    .foregroundStyle(.white)
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .bottom
                    )
                    .padding(.bottom, 5)
            }
        }
        .animation(.easeInOut(duration: 0.14), value: showsControls)
        .animation(.easeInOut(duration: 0.14), value: player.isPlaying)
    }

    private var artworkPlaybackButton: some View {
        Button(action: playbackAction) {
            Group {
                if isLoadingPlayback {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(
                        systemName: isCurrent && player.isPlaying
                            ? "pause.fill"
                            : "play.fill"
                    )
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                }
            }
            .frame(width: 52, height: 52)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .focused($focusedControl, equals: .playback)
        .opacity(showsControls ? (canPlay ? 1 : 0.42) : 0)
        .allowsHitTesting(showsControls)
        .disabled(!canPlay || isLoadingPlayback)
        .animation(.easeInOut(duration: 0.14), value: showsControls)
        .accessibilityLabel(playbackAccessibilityLabel)
        .accessibilityValue(playbackAccessibilityValue)
        .accessibilityHint(isCurrent ? "切换播放状态" : "开始播放")
    }

    private var actionsMenuButton: some View {
        Menu {
            menuActions
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($focusedControl, equals: .actions)
        .opacity(showsControls ? 1 : 0)
        .allowsHitTesting(showsControls)
        .animation(.easeInOut(duration: 0.14), value: showsControls)
        .help("更多\(title)操作")
        .accessibilityLabel("更多操作")
        .accessibilityValue(title)
        .accessibilityHint("显示可用操作")
    }

    @ViewBuilder
    private var menuActions: some View {
        switch item {
        case .artist(let artist):
            NavigationLink(value: Route.catalogArtist(artist)) {
                Label("查看艺人", systemImage: "person")
            }
        case .track(let track):
            Button(action: playbackAction) {
                Label(
                    isCurrent && player.isPlaying ? "暂停" : "播放",
                    systemImage: isCurrent && player.isPlaying ? "pause.fill" : "play.fill"
                )
            }

            Button {
                playNext(track)
            } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }

        case .album(let album):
            Button(action: playbackAction) {
                Label(
                    isCurrent && player.isPlaying ? "暂停" : "播放",
                    systemImage: isCurrent && player.isPlaying ? "pause.fill" : "play.fill"
                )
            }
            .disabled(!canPlay || isLoadingPlayback)

            Button {
                Task { await play(album, shuffled: true) }
            } label: {
                Label("随机播放", systemImage: "shuffle")
            }
            .disabled(!canPlay || isLoadingPlayback)

            NavigationLink(value: Route.catalogAlbum(album)) {
                Label("查看专辑", systemImage: "square.stack")
            }
        }
    }

    private var title: String {
        switch item {
        case .artist(let artist): artist.name
        case .track(let track): track.title
        case .album(let album): album.title
        }
    }

    private var subtitle: String {
        switch item {
        case .artist:
            "艺人"
        case .track(let track):
            "歌曲 · \(track.artistName)"
        case .album(let album):
            "专辑 · \(album.artistNames.joined(separator: " / "))"
        }
    }

    private var supportsPlayback: Bool {
        if case .artist = item { return false }
        return true
    }

    private var showsControls: Bool {
        isHovering || focusedControl != nil
    }

    private var isCurrent: Bool {
        switch item {
        case .artist:
            false
        case .track(let track):
            player.currentTrack?.source == track.source
                && player.currentTrack?.playbackID == track.playbackID
        case .album(let album):
            player.currentTrack?.source == album.source
                && player.currentTrack?.albumID == album.providerID
        }
    }

    private var canPlay: Bool {
        switch item {
        case .artist:
            false
        case .track:
            true
        case .album:
            true
        }
    }

    private var albumTrackSnapshots: [MusicTrackSnapshot] {
        guard case .album(let album) = item else { return [] }
        return sourceTracks.filter { track in
            track.source == album.source && track.albumSnapshot?.id == album.id
        }
    }

    private var playbackAccessibilityLabel: String {
        isCurrent && player.isPlaying ? "暂停\(title)" : "播放\(title)"
    }

    private var playbackAccessibilityValue: String {
        guard isCurrent else { return "未播放" }
        return player.isPlaying ? "正在播放" : "已暂停"
    }

    private func playbackAction() {
        if isCurrent {
            if hasReachedEnd {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        switch item {
        case .artist:
            break
        case .track(let track):
            play(track)
        case .album(let album):
            Task { await play(album, shuffled: false) }
        }
    }

    private var hasReachedEnd: Bool {
        isCurrent && !player.isPlaying && player.progress >= 0.999
    }

    private func play(_ track: MusicTrackSnapshot) {
        do {
            let imported = try CatalogSearchImporter.track(from: track, in: modelContext)
            try modelContext.save()
            player.play(imported, context: modelContext)
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }

    private func playNext(_ track: MusicTrackSnapshot) {
        do {
            let imported = try CatalogSearchImporter.track(from: track, in: modelContext)
            try modelContext.save()
            player.playNext(imported, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    @MainActor
    private func play(_ album: MusicAlbumSnapshot, shuffled: Bool) async {
        guard !isLoadingPlayback else { return }
        isLoadingPlayback = true
        defer { isLoadingPlayback = false }

        let resolvedSnapshots: [MusicTrackSnapshot]
        do {
            resolvedSnapshots = try await resolvedAlbumTrackSnapshots(for: album)
        } catch is CancellationError {
            return
        } catch {
            present(error)
            return
        }
        let snapshots = shuffled ? resolvedSnapshots.shuffled() : resolvedSnapshots
        guard !snapshots.isEmpty else {
            errorMessage = "当前音乐服务没有返回这张专辑的歌曲。"
            isShowingError = true
            return
        }

        do {
            let queue = try snapshots.map {
                try CatalogSearchImporter.track(from: $0, in: modelContext)
            }
            guard let first = queue.first else { return }
            try modelContext.save()
            player.play(first, in: queue, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    @MainActor
    private func resolvedAlbumTrackSnapshots(
        for album: MusicAlbumSnapshot
    ) async throws -> [MusicTrackSnapshot] {
        var resolved = albumTrackSnapshots
        var seen = Set(resolved.map(\.id))
        var seenPageTracks = Set<MusicTrackSnapshot.ID>()
        var pageNumber = 1

        if album.source == .joox,
           !album.providerID.isEmpty,
           !album.providerID.hasPrefix("display:") {
            while true {
                try Task.checkCancellation()
                let page = try await search.albumTracks(
                    for: album,
                    page: pageNumber,
                    limit: 50
                )
                try Task.checkCancellation()

                let previousPageTrackCount = seenPageTracks.count
                seenPageTracks.formUnion(page.items.map(\.id))
                let madeProgress = seenPageTracks.count > previousPageTrackCount
                resolved.append(
                    contentsOf: page.items.filter { seen.insert($0.id).inserted }
                )

                if !page.hasMore || !madeProgress { break }
                pageNumber += 1
            }
            return resolved
        }

        let route = CatalogQueryRoute(query: album.title, source: album.source)
        while true {
            let loadedPage = await search.page(
                for: route,
                number: pageNumber,
                limit: 50
            )

            try Task.checkCancellation()
            guard let page = loadedPage else {
                throw MusicServiceError.requestFailed("没有收到音乐服务的响应")
            }
            if let message = page.errorMessage {
                throw MusicServiceError.requestFailed(message)
            }

            let previousPageTrackCount = seenPageTracks.count
            seenPageTracks.formUnion(page.tracks.map(\.id))
            let madeProgress = seenPageTracks.count > previousPageTrackCount
            let matching = page.tracks.filter { track in
                track.source == album.source && track.albumSnapshot?.id == album.id
            }
            resolved.append(contentsOf: matching.filter { seen.insert($0.id).inserted })

            if !page.hasMore || !madeProgress { break }
            pageNumber += 1
        }

        return resolved
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

private struct BestResultPlaybackIndicator: View {
    let isPlaying: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if isPlaying, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1 / 12)) { context in
                activeBars(phase: context.date.timeIntervalSinceReferenceDate)
            }
        } else if isPlaying {
            activeBars(phase: 0)
        } else {
            pausedDots
        }
    }

    private func activeBars(phase: TimeInterval) -> some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .frame(width: 3, height: activeBarHeight(index: index, phase: phase))
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private var pausedDots: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .frame(width: 3, height: index.isMultiple(of: 2) ? 3 : 5)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private func activeBarHeight(index: Int, phase: TimeInterval) -> CGFloat {
        if reduceMotion {
            return [9, 17, 13, 20][index]
        }
        let speed = 3.0 + (Double(index) * 0.45)
        let wave = (sin((phase * speed) + (Double(index) * 1.35)) + 1) / 2
        return 7 + (CGFloat(wave) * 14)
    }
}

private struct SearchSectionTitle: View {
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.title2.weight(.bold))
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("显示全部\(title)")
    }
}

private struct ArtistSearchCard: View {
    let artist: MusicArtistSnapshot

    var body: some View {
        VStack(spacing: 8) {
            ArtworkView(
                seed: String(describing: artist.id),
                url: artist.artworkURL,
                cornerRadius: 999,
                targetSize: 360
            )
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)

            Text(artist.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .frame(height: 20, alignment: .top)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct SearchPlaylistCard: View {
    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(
                seed: playlist.coverSeed,
                url: playlist.pictureID,
                cornerRadius: 8,
                targetSize: 512
            )
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(playlist.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    SourceBadge(source: playlist.source)
                }
                Text(playlistSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(height: 42, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var playlistSubtitle: String {
        if !playlist.descriptionText.isEmpty { return playlist.descriptionText }
        let count = max(playlist.remoteTrackCount, playlist.entries.count)
        return "\(count) 首歌曲"
    }
}

private func stableUnique<Item: Identifiable>(_ items: [Item]) -> [Item]
where Item.ID: Hashable {
    var seen = Set<Item.ID>()
    return items.filter { seen.insert($0.id).inserted }
}

struct RemoteTrackRow: View {
    let result: MusicTrackSnapshot

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Query private var importedTracks: [Track]
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var isShowingError = false
    @State private var errorMessage = ""

    init(result: MusicTrackSnapshot) {
        self.result = result
        let sourceRaw = result.source.rawValue
        let playbackID = result.playbackID
        _importedTracks = Query(
            filter: #Predicate<Track> {
                $0.sourceRaw == sourceRaw && $0.playbackID == playbackID
            }
        )
    }

    var body: some View {
        TrackMetadataRow(
            artworkSeed: result.id,
            artworkURL: result.artworkReference,
            name: result.title,
            artistName: result.artistName,
            albumName: result.album,
            duration: result.duration,
            isFavorite: importedTrack?.isFavorite == true,
            isCurrent: isCurrent,
            accessibilitySourceName: result.source.displayName,
            play: play,
            toggleFavorite: toggleFavorite
        )
        .contextMenu { contextMenu }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button(action: play) {
            Label("播放", systemImage: "play.fill")
        }

        Button(action: playNext) {
            Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button(action: toggleFavorite) {
            Label(
                importedTrack?.isFavorite == true ? "取消喜欢" : "喜欢",
                systemImage: importedTrack?.isFavorite == true ? "heart.slash" : "heart"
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
    }

    private var importedTrack: Track? {
        importedTracks.first
    }

    private var isCurrent: Bool {
        player.currentTrack?.source == result.source
            && player.currentTrack?.playbackID == result.playbackID
    }

    private var addDestinations: [Playlist] {
        if let importedTrack {
            return library.eligibleDestinations(
                for: importedTrack,
                playlists: playlists
            )
        }

        return playlists.filter { playlist in
            playlist.canAddTracks
                && playlist.kind == .playlist
                && (playlist.ownership == .local || playlist.source == result.source)
        }
    }

    private func play() {
        do {
            let track = try resolvedTrack()
            try modelContext.save()
            player.play(track, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func playNext() {
        do {
            let track = try resolvedTrack()
            try modelContext.save()
            player.playNext(track, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func toggleFavorite() {
        do {
            let track = try resolvedTrack()
            try library.toggleFavorite(track, in: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func add(to playlist: Playlist) {
        Task { @MainActor in
            do {
                let track = try resolvedTrack()
                try await library.add(track, to: playlist, in: modelContext)
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func resolvedTrack() throws -> Track {
        if let importedTrack { return importedTrack }
        return try CatalogSearchImporter.track(from: result, in: modelContext)
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
