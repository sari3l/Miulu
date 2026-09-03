import SwiftUI

struct CatalogSongResultsView: View {
    let route: CatalogQueryRoute

    @Environment(SearchState.self) private var search
    @State private var tracks: [MusicTrackSnapshot] = []
    @State private var nextPage = 1
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var requestGeneration = UUID()

    var body: some View {
        content
            .navigationTitle("歌曲")
            .task(id: route) {
                await reload()
            }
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
                            playbackQueueTitle: "“\(route.query)”的搜索结果"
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
            let generation = requestGeneration
            Task { await loadNext(generation: generation) }
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private var paginationControl: some View {
        if let errorMessage, !tracks.isEmpty {
            paginationError(message: errorMessage)
        } else if hasMore {
            Button {
                let generation = requestGeneration
                Task { await loadNext(generation: generation) }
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
                let generation = requestGeneration
                Task { await loadNext(generation: generation) }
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
                let generation = requestGeneration
                Task { await loadNext(generation: generation) }
            }
            .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity)
    }

    @MainActor
    private func reload() async {
        let generation = UUID()
        requestGeneration = generation
        tracks = []
        nextPage = 1
        hasMore = true
        errorMessage = nil
        isLoading = false
        await loadNext(generation: generation)
    }

    @MainActor
    private func loadNext(generation: UUID) async {
        guard generation == requestGeneration, hasMore, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        let requestedPage = nextPage
        let result = await search.page(
            for: route,
            number: requestedPage,
            limit: route.source == .joox ? 20 : 36
        )
        guard generation == requestGeneration, !Task.isCancelled else { return }
        isLoading = false

        guard let result else {
            errorMessage = "没有收到音乐服务的响应"
            return
        }
        if let message = result.errorMessage {
            errorMessage = message
            return
        }

        errorMessage = nil
        tracks = merging(tracks, with: result.tracks)
        nextPage = requestedPage + 1
        hasMore = result.hasMore
    }
}

struct CatalogAlbumResultsView: View {
    let route: CatalogQueryRoute

    @Environment(SearchState.self) private var search
    @State private var albums: [MusicAlbumSnapshot] = []
    @State private var nextPage = 1
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var requestGeneration = UUID()

    var body: some View {
        content
            .navigationTitle("专辑")
            .task(id: route) {
                await reload()
            }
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
            let generation = requestGeneration
            Task { await loadNext(generation: generation) }
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private var paginationControl: some View {
        if let errorMessage, !albums.isEmpty {
            paginationError(message: errorMessage)
        } else if hasMore {
            Button {
                let generation = requestGeneration
                Task { await loadNext(generation: generation) }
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
                let generation = requestGeneration
                Task { await loadNext(generation: generation) }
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
                let generation = requestGeneration
                Task { await loadNext(generation: generation) }
            }
            .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity)
    }

    @MainActor
    private func reload() async {
        let generation = UUID()
        requestGeneration = generation
        albums = []
        nextPage = 1
        hasMore = true
        errorMessage = nil
        isLoading = false
        await loadNext(generation: generation)
    }

    @MainActor
    private func loadNext(generation: UUID) async {
        guard generation == requestGeneration, hasMore, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        let requestedPage = nextPage
        let result = await search.page(
            for: route,
            number: requestedPage,
            limit: route.source == .joox ? 20 : 30
        )
        guard generation == requestGeneration, !Task.isCancelled else { return }
        isLoading = false

        guard let result else {
            errorMessage = "没有收到音乐服务的响应"
            return
        }
        if let message = result.errorMessage {
            errorMessage = message
            return
        }

        errorMessage = nil
        albums = merging(albums, with: result.albums)
        nextPage = requestedPage + 1
        hasMore = result.albumHasMore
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
