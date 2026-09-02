import SwiftData
import SwiftUI

private struct RankedBestSearchResult {
    let item: BestSearchResult
    let order: SearchResultOrderingKey
    let categoryPriority: Int
}

struct SearchResultsContent: View {
    let query: String
    let source: CatalogSource
    let remoteResults: [SourceSearchResult]
    let isLoading: Bool

    @Query(sort: \Playlist.name) private var playlists: [Playlist]

    var body: some View {
        Group {
            if let errorMessage = fullPageErrorMessage {
                fullPageState {
                    ContentUnavailableView(
                        "搜索失败",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                }
            } else if showsEmptyState {
                fullPageState {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                resultSections
            }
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

    private var resultSections: some View {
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
                }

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
        Text("搜索与播放由当前所选音乐服务提供")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .center)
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

    private var fullPageErrorMessage: String? {
        guard !isLoading,
              !hasRemoteContent,
              matchingPlaylists.isEmpty
        else { return nil }
        return result?.errorMessage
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
        let rankedResults = [
            rankedBestResults(
                result.tracks.map(BestSearchResult.track),
                limit: 4,
                categoryPriority: 0
            ),
            rankedBestResults(
                albums.map(BestSearchResult.album),
                limit: 2,
                categoryPriority: 1
            ),
            rankedBestResults(
                artists.map(BestSearchResult.artist),
                limit: 2,
                categoryPriority: 2
            ),
        ].flatMap { $0 }

        return rankedResults.sorted { lhs, rhs in
            if lhs.order != rhs.order {
                return lhs.order < rhs.order
            }
            return lhs.categoryPriority < rhs.categoryPriority
        }.map(\.item)
    }

    private func rankedBestResults(
        _ candidates: [BestSearchResult],
        limit: Int,
        categoryPriority: Int
    ) -> [RankedBestSearchResult] {
        candidates.enumerated()
            .map { candidate in
                let relevance = candidate.element.relevance(to: query)
                return RankedBestSearchResult(
                    item: candidate.element,
                    order: relevance.orderingKey(providerRank: candidate.offset),
                    categoryPriority: categoryPriority
                )
            }
            .sorted { $0.order < $1.order }
            .prefix(limit)
            .map { $0 }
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
            NavigationLink(value: Route.catalogAlbums(route)) {
                SearchSectionTitle(title: "专辑")
            }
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
