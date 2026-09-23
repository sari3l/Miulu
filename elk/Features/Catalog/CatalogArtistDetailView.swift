import SwiftUI

struct CatalogArtistDetailView: View {
    let artist: MusicArtistSnapshot

    @Environment(SearchState.self) private var search
    @Environment(\.recordsCatalogSearchHistory) private var recordsSearchHistory
    @State private var catalogTracks: [MusicTrackSnapshot] = []
    @State private var catalogArtists: [MusicArtistSnapshot] = []
    @State private var catalogAlbums: [MusicAlbumSnapshot] = []
    @State private var matchingTracks: [MusicTrackSnapshot] = []
    @State private var songsNextPage = 1
    @State private var songsHaveMore = false
    @State private var matchingAlbums: [MusicAlbumSnapshot] = []
    @State private var loadedArtworkURL: String?
    @State private var hasLoadedInitialPage = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var requestGeneration = UUID()
    private let heroHeight: CGFloat = 320

    private var artworkURL: String? { loadedArtworkURL ?? artist.artworkURL }
    private var pageSize: Int { artist.source == .joox ? 20 : 24 }
    private var usesNativeDetail: Bool {
        artist.hasProviderIdentity
    }
    private var route: CatalogQueryRoute {
        CatalogQueryRoute(query: artist.name, source: artist.source)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                ArtistHeroHeader(
                    name: artist.displayName,
                    artworkSeed: artist.id.providerID,
                    artworkURL: artworkURL,
                    tracks: [],
                    remoteTracks: matchingTracks,
                    artist: artist
                )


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
                    ArtistLatestReleaseSection(
                        albums: matchingAlbums,
                        tracks: matchingTracks,
                        destination: .catalogArtistSongs(CatalogArtistSongsRoute(
                            artist: artist, tracks: matchingTracks, nextPage: songsNextPage,
                            pageSize: pageSize, hasMore: songsHaveMore
                        ))
                    )

                    CatalogAlbumGridSection(
                        title: "代表专辑",
                        albums: Array(matchingAlbums.prefix(4)),
                        sourceTracks: matchingTracks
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
                        CatalogPlayableAlbumCard(
                            album: album,
                            sourceTracks: matchingTracks
                        )
                    }

                    CatalogArtistCollaboratorsSection(artist: artist, seedTracks: matchingTracks)
                }
            }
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
#if os(macOS)
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
#endif
        .catalogLibraryMetadata()
        .musicDetailStyle(title: artist.displayName, artwork: artworkURL)
            .toolbar {
#if os(macOS)
                ToolbarSpacer(.flexible, placement: .principal)
                    .hidden()
#endif
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    CatalogFavoriteButton(target: .artist(artist), tracks: matchingTracks)
                }
            }
        .task(id: artist.id) {
            if recordsSearchHistory { search.recordRecentResult(.artist(artist)) }
            await reload()
        }
        .onDisappear {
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

    private var retryButton: some View {
        Button("重试加载") {
            let generation = requestGeneration
            Task { await loadInitialPage(generation: generation) }
        }
        .buttonStyle(.bordered)
        .disabled(isLoading)
    }

    @MainActor
    private func reload() async {
        let generation = UUID()
        requestGeneration = generation
        catalogTracks = []
        catalogArtists = []
        catalogAlbums = []
        matchingTracks = []
        songsNextPage = 1
        songsHaveMore = false
        matchingAlbums = []
        loadedArtworkURL = nil
        hasLoadedInitialPage = false
        isLoading = false
        errorMessage = nil

        seedFromCurrentSearch()

        await loadInitialPage(generation: generation)
    }

    @MainActor
    private func loadInitialPage(generation: UUID) async {
        guard generation == requestGeneration, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer {
            if generation == requestGeneration {
                isLoading = false
            }
        }

        if usesNativeDetail {
            do {
                let content = try await search.artistContent(
                    for: artist,
                    page: 1,
                    limit: pageSize
                )
                guard generation == requestGeneration,
                      !Task.isCancelled else { return }

                catalogTracks = CatalogCollectionSupport.uniqued(
                    content.tracks.items,
                    by: \.id
                )
                songsNextPage = content.tracks.page + 1
                songsHaveMore = content.tracks.hasMore && !content.tracks.items.isEmpty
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
            number: 1,
            limit: pageSize
        )
        guard generation == requestGeneration,
              !Task.isCancelled else { return }
        guard let page else {
            errorMessage = "没有收到音乐服务的响应"
            return
        }
        if let message = page.errorMessage {
            errorMessage = message
            return
        }

        catalogTracks = CatalogCollectionSupport.uniqued(page.tracks, by: \.id)
        songsNextPage = page.page + 1
        songsHaveMore = page.hasMore && !page.tracks.isEmpty
        catalogArtists = CatalogCollectionSupport.uniqued(catalogArtists + page.artists, by: \.id)
        catalogAlbums = CatalogCollectionSupport.uniqued(catalogAlbums + page.albums, by: \.id)
        rebuildDerivedContent()

        hasLoadedInitialPage = true
    }

    @MainActor
    private func rebuildDerivedContent() {
        if usesNativeDetail {
            matchingTracks = UnifiedCatalogIdentity.tracks(catalogTracks)
            matchingAlbums = CatalogCollectionSupport.uniqued(
                catalogAlbums + catalogTracks.compactMap(\.albumSnapshot),
                by: \.id
            )
            return
        }

        let tracks = catalogTracks.filter { track in
            track.artistSnapshots.contains { candidate in
                candidate.matches(artist)
            }
        }
        let directAlbums = catalogAlbums.filter { album in
            album.artists.contains { candidate in
                candidate.matches(artist)
            }
        }

        matchingTracks = UnifiedCatalogIdentity.tracks(tracks)
        matchingAlbums = CatalogCollectionSupport.uniqued(
            directAlbums + tracks.compactMap(\.albumSnapshot),
            by: \.id
        )

        if loadedArtworkURL == nil {
            loadedArtworkURL = (catalogArtists + catalogTracks.flatMap(\.artistSnapshots))
                .first { candidate in
                    candidate.matches(artist) && candidate.artworkURL != nil
                }?
                .artworkURL
        }
    }

    @MainActor
    private func seedFromCurrentSearch() {
        // Search relevance is not an artist's ranking. Wait for the native
        // first page so unrelated search seeds cannot lead the preview.
        guard !usesNativeDetail else { return }
        guard let seed = search.remoteResults.first(where: { $0.source == artist.source })
        else { return }

        catalogTracks = seed.tracks.filter { track in
            track.artistSnapshots.contains { $0.matches(artist) }
        }
        catalogArtists = seed.artists
        catalogAlbums = seed.albums.filter { album in
            album.artists.contains { $0.matches(artist) }
        }
        rebuildDerivedContent()
        hasLoadedInitialPage = !matchingTracks.isEmpty || !matchingAlbums.isEmpty
    }
}
