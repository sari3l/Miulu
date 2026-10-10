import SwiftUI

struct CatalogSongResultsView: View {
    let route: CatalogQueryRoute
    var artistRanking: CatalogArtistSongsRoute? = nil

    @Environment(SearchState.self) private var search
    @State private var pagination = CatalogCollectionPagination<LoadRequest, MusicTrackSnapshot>()
    private var tracks: [MusicTrackSnapshot] { pagination.items }
    private var nextPage: Int { pagination.nextPage }
    private var hasMore: Bool { pagination.hasMore }
    private var isLoading: Bool { pagination.isLoading }
    private var errorMessage: String? { pagination.errorMessage }
    private var loadRequest: LoadRequest { LoadRequest(route: route, ranking: artistRanking) }

    private struct LoadRequest: Hashable {
        let route: CatalogQueryRoute
        let ranking: CatalogArtistSongsRoute?
    }

    var body: some View {
        content
            .catalogLibraryMetadata()
            .navigationTitle(artistRanking == nil ? "歌曲" : "歌曲排行")
            .task(id: loadRequest) {
                let shouldLoad = pagination.prepare(loadRequest, seed: artistRanking?.tracks ?? [],
                                   nextPage: artistRanking?.nextPage ?? 1,
                                   hasMore: artistRanking?.hasMore ?? true)
                if shouldLoad { await loadNext() }
            }
            .onDisappear { pagination.cancelLoading() }
    }

    @ViewBuilder
    private var content: some View {
        if tracks.isEmpty, isLoading {
            ScrollView {
                loadingState
                    .padding(.horizontal, 24)
                    .padding(.bottom, 40)
            }
        } else if tracks.isEmpty, let errorMessage {
            CenteredContentState {
                errorState(errorMessage)
                    .padding(24)
            }
        } else if tracks.isEmpty, !hasMore {
            CenteredContentState {
                ContentUnavailableView.search(text: route.query)
                    .padding(24)
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(tracks) { track in
                        RemoteTrackRow(
                            result: track,
                            playbackQueue: tracks,
                            playbackQueueTitle: artistRanking == nil ? "“\(route.query)”的搜索结果" : "\(route.query)的歌曲排行"
                        )
                        Divider()
                    }

                    paginationControl
                        .padding(.top, 16)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
            }
        }
    }

    private var loadingState: some View {
        TrackListSkeleton(rowCount: 7)
            .frame(maxWidth: .infinity, alignment: .top)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 12) {
            ContentUnavailableView(
                "歌曲加载失败",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
            retryButton
        }
    }

    private var retryButton: some View {
        Button("重试加载") {
            Task { await loadNext(forceRefresh: true) }
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private var paginationControl: some View {
        if let errorMessage, !tracks.isEmpty {
            paginationError(message: errorMessage)
        } else if hasMore {
            Button {
                Task { await loadNext() }
            } label: {
                HStack(spacing: 8) {
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isLoading ? "正在加载…" : "加载更多")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderless)
            .disabled(isLoading)
            .id(nextPage)
            .onAppear {
                guard !isLoading else { return }
                Task { await loadNext() }
            }
        } else if !tracks.isEmpty {
            Text("已显示全部歌曲")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
        }
    }

    private func paginationError(message: String) -> some View {
        VStack(spacing: 10) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("重试加载") {
                Task { await loadNext(forceRefresh: true) }
            }
            .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity)
    }

    @MainActor
    private func loadNext(forceRefresh: Bool = false) async {
        let request = loadRequest
        await pagination.loadNext(for: request, fetch: { pageNumber in
            let result: SourceSearchResult?
            if let ranking = request.ranking, ranking.usesNativeDetail {
                let content = try await search.artistContent(for: ranking.artist, page: pageNumber, limit: ranking.pageSize)
                result = SourceSearchResult(source: ranking.artist.source, page: pageNumber,
                    hasMore: content.tracks.hasMore && !content.tracks.items.isEmpty,
                    tracks: content.tracks.items, errorMessage: nil)
            } else {
                result = await search.page(for: request.route, number: pageNumber,
                    limit: request.ranking?.pageSize ?? (request.route.source == .joox ? 20 : 36),
                    forceRefresh: forceRefresh)
            }
            try Task.checkCancellation()
            guard let result else { throw MusicServiceError.requestFailed("没有收到音乐服务的响应") }
            if let message = result.errorMessage { throw MusicServiceError.requestFailed(message) }
            let pageTracks = result.tracks.filter { track in
                guard let ranking = request.ranking, !ranking.usesNativeDetail else { return true }
                return track.artistSnapshots.contains { $0.matches(ranking.artist) }
            }
            return CatalogCollectionPage(items: pageTracks, hasMore: result.hasMore)
        }, merge: { existing, incoming in
            let input = merging(existing, with: incoming)
            return await Task.detached(priority: .userInitiated) { UnifiedCatalogIdentity.tracks(input) }.value
        })
    }

}

struct CatalogAlbumResultsView: View {
    let route: CatalogQueryRoute

    @Environment(SearchState.self) private var search
    @State private var pagination = CatalogCollectionPagination<CatalogQueryRoute, MusicAlbumSnapshot>()
    private var albums: [MusicAlbumSnapshot] { pagination.items }
    private var nextPage: Int { pagination.nextPage }
    private var hasMore: Bool { pagination.hasMore }
    private var isLoading: Bool { pagination.isLoading }
    private var errorMessage: String? { pagination.errorMessage }

    var body: some View {
        content
            .catalogLibraryMetadata()
            .navigationTitle("专辑")
            .task(id: route) {
                if pagination.prepare(route) { await loadNext() }
            }
            .onDisappear { pagination.cancelLoading() }
    }

    @ViewBuilder
    private var content: some View {
        if albums.isEmpty, isLoading {
            ScrollView {
                MediaGridSkeleton(
                    count: 10,
                    minimumCardWidth: 170,
                    maximumColumns: 5
                )
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(24)
                .padding(.bottom, 32)
            }
        } else if albums.isEmpty, let errorMessage {
            CenteredContentState {
                VStack(spacing: 12) {
                    ContentUnavailableView(
                        "专辑加载失败",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                    retryButton
                }
                .padding(24)
            }
        } else if albums.isEmpty, !hasMore {
            CenteredContentState {
                ContentUnavailableView.search(text: route.query)
                    .padding(24)
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ResponsiveMediaGrid(
                        items: albums,
                        minimumCardWidth: 170,
                        maximumColumns: 5
                    ) { album in
                        CatalogPlayableAlbumCard(album: album)
                    }

                    paginationControl
                }
                .padding(24)
                .padding(.bottom, 32)
            }
        }
    }

    private var retryButton: some View {
        Button("重试加载") {
            Task { await loadNext(forceRefresh: true) }
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private var paginationControl: some View {
        if let errorMessage, !albums.isEmpty {
            paginationError(message: errorMessage)
        } else if hasMore {
            Button {
                Task { await loadNext() }
            } label: {
                HStack(spacing: 8) {
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isLoading ? "正在加载…" : "加载更多")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderless)
            .disabled(isLoading)
            .id(nextPage)
            .onAppear {
                guard !isLoading else { return }
                Task { await loadNext() }
            }
        } else if !albums.isEmpty {
            Text("已显示全部专辑")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
        }
    }

    private func paginationError(message: String) -> some View {
        VStack(spacing: 10) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("重试加载") {
                Task { await loadNext(forceRefresh: true) }
            }
            .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity)
    }

    @MainActor
    private func loadNext(forceRefresh: Bool = false) async {
        let request = route
        await pagination.loadNext(for: request, fetch: { pageNumber in
            let result = await search.page(for: request, number: pageNumber,
                limit: request.source == .joox ? 20 : 30, forceRefresh: forceRefresh)
            try Task.checkCancellation()
            guard let result else { throw MusicServiceError.requestFailed("没有收到音乐服务的响应") }
            if let message = result.errorMessage { throw MusicServiceError.requestFailed(message) }
            return CatalogCollectionPage(items: result.albums, hasMore: result.albumHasMore)
        }, merge: { merging($0, with: $1) })
    }

}

private func merging<Item: Identifiable>(
    _ existing: [Item],
    with incoming: [Item]
) -> [Item] where Item.ID: Hashable {
    var seen = Set(existing.map(\.id))
    var merged = existing
    merged.append(contentsOf: incoming.filter { seen.insert($0.id).inserted })
    return merged
}
