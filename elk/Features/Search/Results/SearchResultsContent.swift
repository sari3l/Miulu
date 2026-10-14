import SwiftData
import SwiftUI

struct SearchResultsContent: View {
    let query: String
    let source: CatalogSource
    let remoteResults: [SourceSearchResult]
    let isLoading: Bool

    @Environment(\.catalogLibraryMetadata) private var libraryMetadata
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] { libraryRead.playlistsByName }
    @Environment(SearchState.self) private var search
    @State private var presentation = SearchResultsPresentation(result: nil, bestResults: [])
    @State private var renderedRequest: MergeRequest?
    @State private var matchingPlaylistIDs: Set<UUID> = []

    private struct MergeRequest: Equatable, Sendable {
        let query: String
        let source: CatalogSource
        let libraryRevision: UUID
        let results: [SourceSearchResult]
    }

    var body: some View {
        let requested = mergeRequest
        let isPreparing = isLoading || renderedRequest != requested
        let hasContent = hasRemoteContent || !matchingPlaylists.isEmpty
        return Group {
            if !isPreparing, !hasContent, let errorMessage = result?.errorMessage {
                fullPageState {
                    ContentUnavailableView {
                        Label("搜索暂不可用", systemImage: "magnifyingglass")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") { search.retrySearch() }
                            .buttonStyle(.bordered)
                    }
                }
            } else if !isPreparing, !hasContent {
                fullPageState {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                resultSections(isPreparing: isPreparing)
            }
        }
        .task(id: requested) {
            // Copy-on-write value capture is cheap; neither SwiftData reads nor
            // the full library payload participates in task identity equality.
            let metadata = libraryMetadata
            let task = Task.detached(priority: .userInitiated) {
                let presentation = SearchResultsPresentation.make(
                    query: requested.query, source: requested.source,
                    pages: requested.results, identities: metadata.identities
                )
                let matchingIDs = Set(metadata.playlists.filter { $0.matches(requested.query) }.map(\.id))
                return (presentation, matchingIDs)
            }
            let (value, playlistIDs) = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled else { return }
            presentation = value
            matchingPlaylistIDs = playlistIDs
            renderedRequest = requested
        }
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

    private func resultSections(isPreparing: Bool) -> some View {
#if os(iOS)
        IOSSearchResultsView(
            query: query,
            result: result,
            bestResults: bestResults,
            playlists: matchingPlaylists,
            isLoading: isPreparing
        )
#else
        LazyVStack(alignment: .leading, spacing: 32) {
            if isPreparing, result == nil {
                SearchLoadingSkeleton()
            } else if isPreparing {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在搜索\(source.displayName)…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let result {
                if hasRemoteContent {
                    if !bestResults.isEmpty { bestResultsSection }
                    if !artists.isEmpty { artistsSection }
                    if !albums.isEmpty { albumsSection }
                    if !result.tracks.isEmpty { songsSection(result.tracks) }
                }
            }

            if !matchingPlaylists.isEmpty {
                relatedPlaylistsSection
            }

            sourceAttribution
                .padding(.top, 8)
        }
        .padding(24)
#endif
    }

    private func fullPageState<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        ZStack(alignment: .bottom) {
            CenteredContentState {
                content()
                    .padding(.horizontal, 24)
            }

            sourceAttribution
                .padding(24)
        }
        .frame(maxWidth: .infinity)
        .containerRelativeFrame(.vertical)
    }

    private var sourceAttribution: some View {
        Text("搜索与播放由已开启的音乐服务提供")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    private var mergeRequest: MergeRequest {
        MergeRequest(query: query, source: source, libraryRevision: libraryMetadata.revision,
                     results: remoteResults)
    }

    private var result: SourceSearchResult? { renderedRequest?.query == query ? presentation.result : nil }
    private var bestResults: [BestSearchResult] { renderedRequest?.query == query ? presentation.bestResults : [] }

    private var hasRemoteContent: Bool {
        guard let result else { return false }
        return !result.tracks.isEmpty || !result.artists.isEmpty || !result.albums.isEmpty
    }

    private var artists: [MusicArtistSnapshot] {
        guard let result else { return [] }
        return result.artists
    }

    private var albums: [MusicAlbumSnapshot] {
        guard let result else { return [] }
        return result.albums
    }

    private var route: CatalogQueryRoute {
        CatalogQueryRoute(query: query, source: source)
    }

    @ViewBuilder private func collectionLink(title: String, albums: Bool) -> some View {
        if remoteResults.count > 1 {
            Menu {
                ForEach(remoteResults) { result in
                    let route = CatalogQueryRoute(query: query, source: result.source)
                    NavigationLink(result.source.displayName, value: albums ? Route.catalogAlbums(route) : .catalogSongs(route))
                }
            } label: { SearchSectionTitle(title: title) }
            .menuStyle(.borderlessButton)
        } else {
            NavigationLink(value: albums ? Route.catalogAlbums(route) : .catalogSongs(route)) {
                SearchSectionTitle(title: title)
            }
        }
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
                    BestSearchResultCard(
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
            collectionLink(title: "专辑", albums: true)
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(albums) { album in
                        CatalogPlayableAlbumCard(
                            album: album,
                            sourceTracks: result?.tracks ?? []
                        )
                        .containerRelativeFrame(
                            .horizontal,
                            count: visibleAlbumCount,
                            span: 1,
                            spacing: 16
                        )
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private func songsSection(_ tracks: [MusicTrackSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            collectionLink(title: "歌曲", albums: false)
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(62), spacing: 0), count: 3),
                    spacing: 24
                ) {
                    ForEach(tracks.prefix(15)) { track in
                        RemoteTrackRow(
                            result: track,
                            playbackQueue: tracks,
                            playbackQueueTitle: "“\(route.query)”的搜索结果"
                        )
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
                        LibraryPlayablePlaylistCard(playlist: playlist)
                            .containerRelativeFrame(
                                .horizontal,
                                count: visibleAlbumCount,
                                span: 1,
                                spacing: 16
                            )
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private var matchingPlaylists: [LibraryPlaylistValue] {
#if os(iOS)
        // The iOS library scope has its own results; channel search must not
        // silently mix in local playlist matches.
        return []
#else
        guard renderedRequest?.query == query else { return [] }
        return playlists.filter { matchingPlaylistIDs.contains($0.localID) }
#endif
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
    @Environment(\.catalogLibraryMetadata) private var libraryMetadata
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

            HStack(spacing: 5) {
                Text(MusicDisplayText.simplified(artist.name))
                if libraryMetadata.isFavorite(.artist(artist)) {
                    Image(systemName: "star.fill").foregroundStyle(.tint).accessibilityLabel("已收藏")
                }
            }
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .frame(height: 20, alignment: .top)
        }
        .frame(maxWidth: .infinity)
    }
}

private func stableUnique<Item: Identifiable>(_ items: [Item]) -> [Item]
where Item.ID: Hashable {
    var seen = Set<Item.ID>()
    return items.filter { seen.insert($0.id).inserted }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
