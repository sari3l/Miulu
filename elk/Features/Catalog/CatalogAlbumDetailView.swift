import SwiftUI
struct CatalogAlbumDetailView: View {
    let album: MusicAlbumSnapshot

    @Environment(SearchState.self) private var search
    @Environment(\.recordsCatalogSearchHistory) private var recordsSearchHistory
    @State private var tracks: [MusicTrackSnapshot] = []
    @State private var detailPageTrackIDs: Set<MusicTrackSnapshot.ID> = []
    @State private var nextPage = 1
    @State private var hasMore = true
    @State private var hasLoadedInitialPage = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var requestGeneration = UUID()
    @State private var loadTask: Task<Void, Never>?
    @State private var detailHeaderHeight: CGFloat = 0

    private var usesNativeDetail: Bool {
        !album.providerID.isEmpty
            && !album.providerID.hasPrefix("display:")
    }

    var body: some View {
        let layout = PlaylistTrackLayout(content: .album)
        List {
            CatalogAlbumHeroHeader(album: album, tracks: tracks)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    guard abs(newHeight - detailHeaderHeight) >= 1 else { return }
                    detailHeaderHeight = newHeight
                }
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

#if !os(iOS)
            if !tracks.isEmpty {
                PlaylistTrackColumnHeader(layout: layout)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
#endif

            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
#if os(iOS)
                RemoteTrackRow(result: track, playbackQueue: tracks, playbackQueueTitle: album.title,
                               recordsSearchHistory: false, albumTrackNumber: index + 1,
                               originCatalogAlbumID: album.id)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowBackground(Color.clear)
#else
                CatalogAlbumTrackRow(
                    track: track,
                    playbackQueue: tracks,
                    playbackQueueTitle: album.title,
                    layout: layout,
                    originCatalogAlbumID: album.id
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
#endif
            }

            if isLoading, tracks.isEmpty {
                TrackListSkeleton(
                    rowCount: 6,
                    leadingAccessoryWidth: PlaylistTrackColumnMetrics.favoriteWidth
                        + PlaylistTrackColumnMetrics.favoriteContentSpacing
                )
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity, minHeight: 220, alignment: .top)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if !tracks.isEmpty, let errorMessage {
                VStack(spacing: 10) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    retryButton
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if !tracks.isEmpty, isLoading {
                ProgressView("正在加载更多…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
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
                artists: RelatedArtistItem.catalogArtists(in: tracks)
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(RelatedArtistsSection.backgroundColor)
        }
        .listStyle(.plain)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .overlay {
            if let errorMessage, tracks.isEmpty, !isLoading {
                CenteredContentState(topInset: detailHeaderHeight) {
                    VStack(spacing: 12) {
                        ContentUnavailableView(
                            "专辑歌曲加载失败",
                            systemImage: "exclamationmark.triangle",
                            description: Text(errorMessage)
                        )
                        retryButton
                    }
                }
            } else if hasLoadedInitialPage, tracks.isEmpty, !isLoading {
                CenteredContentState(topInset: detailHeaderHeight) {
                    ContentUnavailableView(
                        "没有找到专辑歌曲",
                        systemImage: "square.stack",
                        description: Text("当前音乐服务没有返回这张专辑的歌曲。")
                    )
                }
                .allowsHitTesting(false)
            }
        }
        .catalogLibraryMetadata()
        .musicDetailStyle(title: album.title, artwork: album.artworkURL)
            .toolbar {
#if os(macOS)
                ToolbarSpacer(.flexible, placement: .principal)
                    .hidden()
#endif
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    CatalogFavoriteButton(target: .album(album), tracks: tracks)
                }
            }
        .task(id: album.id) {
            if recordsSearchHistory { search.recordRecentResult(.album(album)) }
            await reload()
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
            requestGeneration = UUID()
            isLoading = false
        }
    }

    private var retryButton: some View {
        Button("重试加载") {
            startLoading()
        }
        .buttonStyle(.bordered)
        .disabled(isLoading)
    }

    @MainActor
    private func reload() async {
        loadTask?.cancel()
        loadTask = nil

        let generation = UUID()
        requestGeneration = generation
        tracks = []
        detailPageTrackIDs = []
        nextPage = 1
        hasMore = true
        hasLoadedInitialPage = false
        isLoading = false
        errorMessage = nil

        seedFromCurrentSearch()
        await loadRemainingPages(generation: generation)
    }

    @MainActor
    private func startLoading() {
        guard hasMore, !isLoading else { return }
        let generation = requestGeneration
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            await loadRemainingPages(generation: generation)
        }
    }

    @MainActor
    private func loadRemainingPages(generation: UUID) async {
        guard generation == requestGeneration, hasMore, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer {
            if generation == requestGeneration { isLoading = false }
        }

        if usesNativeDetail {
            while hasMore {
                let requestedPage = nextPage
                do {
                    let page = try await search.albumTracks(
                        for: album,
                        page: requestedPage,
                        limit: 50
                    )
                    guard generation == requestGeneration,
                          requestedPage == nextPage,
                          !Task.isCancelled else { return }

                    let previousTrackCount = detailPageTrackIDs.count
                    detailPageTrackIDs.formUnion(page.items.map(\.id))
                    let madeProgress = detailPageTrackIDs.count > previousTrackCount
                    // Search seeds are provisional; the native endpoint owns
                    // the album's track order and complete membership.
                    let ordered = requestedPage == 1 ? page.items : tracks + page.items
                    tracks = CatalogCollectionSupport.uniqued(ordered, by: \.id)
                    nextPage = requestedPage + 1
                    hasMore = page.hasMore && madeProgress
                    hasLoadedInitialPage = true
                } catch is CancellationError {
                    return
                } catch {
                    guard generation == requestGeneration, !Task.isCancelled else { return }
                    errorMessage = error.localizedDescription
                    return
                }
            }
            return
        }

        let route = CatalogQueryRoute(query: album.title, source: album.source)
        while hasMore {
            let requestedPage = nextPage
            guard let page = await search.page(
                for: route,
                number: requestedPage,
                limit: 50
            ) else {
                guard generation == requestGeneration, !Task.isCancelled else { return }
                errorMessage = "没有收到音乐服务的响应"
                return
            }
            guard generation == requestGeneration,
                  requestedPage == nextPage,
                  !Task.isCancelled else { return }
            if let message = page.errorMessage {
                errorMessage = message
                return
            }

            let previousTrackCount = detailPageTrackIDs.count
            detailPageTrackIDs.formUnion(page.tracks.map(\.id))
            let madeProgress = detailPageTrackIDs.count > previousTrackCount
            let matching = page.tracks.filter { $0.albumSnapshot?.id == album.id }
            tracks = CatalogCollectionSupport.uniqued(tracks + matching, by: \.id)
            nextPage = requestedPage + 1
            hasMore = page.hasMore && madeProgress
            hasLoadedInitialPage = true
        }
    }

    @MainActor
    private func seedFromCurrentSearch() {
        guard let seed = search.remoteResults.first(where: { $0.source == album.source })
        else { return }
        tracks = seed.tracks.filter { $0.albumSnapshot?.id == album.id }
        hasLoadedInitialPage = !tracks.isEmpty
    }
}
