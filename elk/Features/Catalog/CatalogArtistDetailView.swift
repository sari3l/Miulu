import SwiftUI
struct CatalogArtistDetailView: View {
    let artist: MusicArtistSnapshot

    @Environment(SearchState.self) private var search
    @State private var catalogTracks: [MusicTrackSnapshot] = []
    @State private var catalogArtists: [MusicArtistSnapshot] = []
    @State private var catalogAlbums: [MusicAlbumSnapshot] = []
    @State private var matchingTracks: [MusicTrackSnapshot] = []
    @State private var matchingAlbums: [MusicAlbumSnapshot] = []
    @State private var relatedArtists: [RelatedArtistItem] = []
    @State private var loadedArtworkURL: String?
    @State private var detailPageTrackIDs: Set<MusicTrackSnapshot.ID> = []
    @State private var detailPageAlbumIDs: Set<MusicAlbumSnapshot.ID> = []
    @State private var nextPage = 1
    @State private var hasMore = true
    @State private var hasLoadedInitialPage = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var requestGeneration = UUID()
    @State private var loadTask: Task<Void, Never>?
    @State private var isUserScrolling = false
    @State private var scrollInteraction = 0
    @State private var lastPagingInteraction = 0
    @State private var heroHeight: CGFloat = 0

    private var artworkURL: String? { loadedArtworkURL ?? artist.artworkURL }
    private var pageSize: Int { artist.source == .joox ? 20 : 24 }
    private var usesNativeJooxDetail: Bool {
        artist.source == .joox
            && !artist.providerID.isEmpty
            && !artist.providerID.hasPrefix("display:")
    }
    private var route: CatalogQueryRoute {
        CatalogQueryRoute(query: artist.name, source: artist.source)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                ArtistHeroHeader(
                    name: artist.name,
                    artworkSeed: artist.id.providerID,
                    artworkURL: artworkURL,
                    sourceName: artist.source.displayName,
                    tracks: [],
                    remoteTracks: matchingTracks
                )
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    guard abs(newHeight - heroHeight) >= 1 else { return }
                    heroHeight = newHeight
                }

                if isLoading, !hasLoadedInitialPage {
                    VStack(alignment: .leading, spacing: 24) {
                        TrackListSkeleton(rowCount: 4)
                        MediaGridSkeleton(
                            count: 4,
                            minimumCardWidth: 180,
                            maximumColumns: 4
                        )
                    }
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity, minHeight: 220, alignment: .top)
                } else if !showsCenteredState {
                    CatalogTopTracksSection(
                        title: "歌曲排行",
                        tracks: Array(matchingTracks.prefix(24)),
                        destination: .catalogSongs(
                            route
                        )
                    )

                    CatalogAlbumGridSection(
                        title: "代表专辑",
                        albums: Array(matchingAlbums.prefix(4))
                    )

                    Shelf(
                        title: "专辑",
                        items: matchingAlbums,
                        minimumCardWidth: 180,
                        maximumVisibleCards: 5,
                        showsTitleChevron: true,
                        titleRoute: Route.catalogAlbums(
                            route
                        )
                    ) { album in
                        NavigationLink(value: Route.catalogAlbum(album)) {
                            MediaCard(
                                title: album.title,
                                subtitle: album.artistNames.joined(separator: " / "),
                                seed: album.id.providerID,
                                url: album.artworkURL
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    RelatedArtistsSection(
                        title: "合作艺人",
                        artists: relatedArtists
                    )
                    .background(RelatedArtistsSection.backgroundColor)
                }

                if !showsCenteredState {
                    paginationStatus
                }
            }
#if os(macOS)
            .padding(.bottom, 18)
#else
            .padding(.vertical, 18)
#endif
        }
        .overlay {
            if let centeredErrorMessage {
                CenteredContentState(topInset: heroHeight) {
                    initialErrorState(centeredErrorMessage)
                        .padding(20)
                }
            } else if showsCenteredEmptyState {
                CenteredContentState(topInset: heroHeight) {
                    ContentUnavailableView(
                        "没有找到艺人内容",
                        systemImage: "music.mic",
                        description: Text("当前音乐服务没有返回这个艺人的歌曲或专辑。")
                    )
                    .padding(20)
                }
                .allowsHitTesting(false)
            }
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 480
        } action: { _, nearBottom in
            if nearBottom, isUserScrolling {
                requestNextPageForCurrentScroll()
            }
        }
        .onScrollPhaseChange { oldPhase, newPhase, context in
            if newPhase.isScrolling, !oldPhase.isScrolling {
                scrollInteraction += 1
            }
            isUserScrolling = newPhase.isScrolling
            if context.geometry.visibleRect.maxY
                >= context.geometry.contentSize.height - 480,
               oldPhase.isScrolling || newPhase.isScrolling {
                requestNextPageForCurrentScroll()
            }
        }
#if os(macOS)
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
#endif
        .navigationTitle(artist.name)
        .task(id: artist.id) {
            await reload()
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
            requestGeneration = UUID()
            isLoading = false
        }
    }

    private func initialErrorState(_ message: String) -> some View {
        VStack(spacing: 12) {
            ContentUnavailableView(
                "艺人内容加载失败",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
            retryButton
        }
    }

    private var centeredErrorMessage: String? {
        guard !isLoading,
              matchingTracks.isEmpty,
              matchingAlbums.isEmpty
        else { return nil }
        return errorMessage
    }

    private var showsCenteredEmptyState: Bool {
        hasLoadedInitialPage
            && !isLoading
            && errorMessage == nil
            && matchingTracks.isEmpty
            && matchingAlbums.isEmpty
    }

    private var showsCenteredState: Bool {
        centeredErrorMessage != nil || showsCenteredEmptyState
    }

    @ViewBuilder
    private var paginationStatus: some View {
        if hasLoadedInitialPage, let errorMessage {
            VStack(spacing: 10) {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                retryButton
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
        } else if hasLoadedInitialPage, isLoading {
            ProgressView("正在加载更多…")
                .controlSize(.small)
                .frame(maxWidth: .infinity)
        } else if hasLoadedInitialPage, hasMore {
            Button("加载更多") {
                startNextPageLoad()
            }
            .buttonStyle(.borderless)
            .frame(maxWidth: .infinity)
        }
    }

    private var retryButton: some View {
        Button("重试加载") {
            startNextPageLoad()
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
        catalogTracks = []
        catalogArtists = []
        catalogAlbums = []
        matchingTracks = []
        matchingAlbums = []
        relatedArtists = []
        loadedArtworkURL = nil
        detailPageTrackIDs = []
        detailPageAlbumIDs = []
        nextPage = 1
        hasMore = true
        hasLoadedInitialPage = false
        isLoading = false
        errorMessage = nil
        isUserScrolling = false
        scrollInteraction = 0
        lastPagingInteraction = 0

        seedFromCurrentSearch()

        await loadNextPage(generation: generation)
    }

    @MainActor
    private func startNextPageLoad() {
        guard hasMore, !isLoading else { return }
        let generation = requestGeneration
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            await loadNextPage(generation: generation)
        }
    }

    @MainActor
    private func requestNextPageForCurrentScroll() {
        guard scrollInteraction != lastPagingInteraction,
              hasMore,
              !isLoading else { return }
        lastPagingInteraction = scrollInteraction
        startNextPageLoad()
    }

    @MainActor
    private func loadNextPage(generation: UUID) async {
        guard generation == requestGeneration, hasMore, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        let requestedPage = nextPage
        defer {
            if generation == requestGeneration {
                isLoading = false
            }
        }

        if usesNativeJooxDetail {
            do {
                let content = try await search.artistContent(
                    for: artist,
                    page: requestedPage,
                    limit: pageSize
                )
                guard generation == requestGeneration,
                      requestedPage == nextPage,
                      !Task.isCancelled else { return }

                let previousTrackCount = detailPageTrackIDs.count
                let previousAlbumCount = detailPageAlbumIDs.count
                detailPageTrackIDs.formUnion(content.tracks.items.map(\.id))
                detailPageAlbumIDs.formUnion(content.albums.items.map(\.id))
                let trackProgress = detailPageTrackIDs.count > previousTrackCount
                let albumProgress = detailPageAlbumIDs.count > previousAlbumCount
                catalogTracks = CatalogCollectionSupport.uniqued(
                    catalogTracks + content.tracks.items,
                    by: \.id
                )
                catalogAlbums = CatalogCollectionSupport.uniqued(
                    catalogAlbums + content.albums.items,
                    by: \.id
                )
                catalogArtists = CatalogCollectionSupport.uniqued(
                    catalogArtists
                        + content.tracks.items.flatMap(\.artistSnapshots)
                        + content.albums.items.flatMap(\.artists),
                    by: \.id
                )
                rebuildDerivedContent()

                nextPage = requestedPage + 1
                hasMore = (content.tracks.hasMore || content.albums.hasMore)
                    && (trackProgress || albumProgress)
                hasLoadedInitialPage = true
            } catch is CancellationError {
                return
            } catch {
                guard generation == requestGeneration else { return }
                errorMessage = error.localizedDescription
            }
            return
        }

        let page = await search.page(
            for: route,
            number: requestedPage,
            limit: pageSize
        )
        guard generation == requestGeneration,
              requestedPage == nextPage,
              !Task.isCancelled else { return }
        guard let page else {
            errorMessage = "没有收到音乐服务的响应"
            return
        }
        if let message = page.errorMessage {
            errorMessage = message
            return
        }

        let previousTrackCount = detailPageTrackIDs.count
        detailPageTrackIDs.formUnion(page.tracks.map(\.id))
        let trackProgress = detailPageTrackIDs.count > previousTrackCount
        catalogTracks = CatalogCollectionSupport.uniqued(catalogTracks + page.tracks, by: \.id)
        catalogArtists = CatalogCollectionSupport.uniqued(catalogArtists + page.artists, by: \.id)
        catalogAlbums = CatalogCollectionSupport.uniqued(catalogAlbums + page.albums, by: \.id)
        rebuildDerivedContent()

        nextPage = requestedPage + 1
        hasMore = page.hasMore && trackProgress
        hasLoadedInitialPage = true
    }

    @MainActor
    private func rebuildDerivedContent() {
        if usesNativeJooxDetail {
            matchingTracks = catalogTracks
            matchingAlbums = CatalogCollectionSupport.uniqued(
                catalogAlbums + catalogTracks.compactMap(\.albumSnapshot),
                by: \.id
            )
            relatedArtists = RelatedArtistItem.catalogCollaborators(
                in: catalogTracks,
                excluding: artist
            )
            return
        }

        let tracks = catalogTracks.filter { track in
            track.artistSnapshots.contains { candidate in
                matches(candidate, artist)
            }
        }
        let directAlbums = catalogAlbums.filter { album in
            album.artists.contains { candidate in
                matches(candidate, artist)
            }
        }

        matchingTracks = tracks
        matchingAlbums = CatalogCollectionSupport.uniqued(
            directAlbums + tracks.compactMap(\.albumSnapshot),
            by: \.id
        )
        relatedArtists = RelatedArtistItem.catalogCollaborators(
            in: tracks,
            excluding: artist
        )

        if loadedArtworkURL == nil {
            loadedArtworkURL = (catalogArtists + catalogTracks.flatMap(\.artistSnapshots))
                .first { candidate in
                    matches(candidate, artist) && candidate.artworkURL != nil
                }?
                .artworkURL
        }
    }

    @MainActor
    private func seedFromCurrentSearch() {
        guard let seed = search.remoteResults.first(where: { $0.source == artist.source })
        else { return }

        catalogTracks = seed.tracks.filter { track in
            track.artistSnapshots.contains { $0.id == artist.id }
        }
        catalogArtists = seed.artists
        catalogAlbums = seed.albums.filter { album in
            album.artists.contains { $0.id == artist.id }
        }
        rebuildDerivedContent()
        hasLoadedInitialPage = !matchingTracks.isEmpty || !matchingAlbums.isEmpty
    }
}

private func matches(
    _ candidate: MusicArtistSnapshot,
    _ target: MusicArtistSnapshot
) -> Bool {
    guard candidate.source == target.source else { return false }
    if !target.providerID.hasPrefix("display:") {
        return candidate.id == target.id
    }
    return CatalogCollectionSupport.normalized(candidate.name)
        == CatalogCollectionSupport.normalized(target.name)
}
