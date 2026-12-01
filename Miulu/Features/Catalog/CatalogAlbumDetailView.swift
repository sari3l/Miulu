import SwiftUI
struct CatalogAlbumDetailView: View {
    let album: MusicAlbumSnapshot

    @Environment(SearchState.self) private var search
    @Environment(\.recordsCatalogSearchHistory) private var recordsSearchHistory
    @State private var tracks: [MusicTrackSnapshot] = []
    @State private var tracksRevision = UUID()
    @State private var derived = CatalogTrackDerivedPresentation()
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

            ForEach(tracks.enumerated(), id: \.element.id) { index, track in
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
                    totalDuration: derived.loadedRevision == tracksRevision ? derived.totalDuration : 0
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            RelatedArtistsSection(
                artists: derived.loadedRevision == tracksRevision ? derived.artists : []
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(RelatedArtistsSection.backgroundColor)
        }
        .task(id: tracksRevision) { await derived.load(tracks, revision: tracksRevision) }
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
                    MusicCollectionMenu(title: album.title, tracks: tracks.map(CatalogSearchImporter.transientTrack), album: album,
                                        isReady: hasLoadedInitialPage && !hasMore && !isLoading && errorMessage == nil)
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
        tracksRevision = UUID()
        detailPageTrackIDs = []
        nextPage = 1
        hasMore = true
        hasLoadedInitialPage = false
        isLoading = false
        errorMessage = nil

        await seedFromCurrentSearch(generation: generation)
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

                    // Search seeds are provisional; the native endpoint owns
                    // the album's track order and complete membership.
                    let existing = tracks, incoming = page.items
                    let work = Task.detached(priority: .userInitiated) {
                        let ordered = requestedPage == 1 ? incoming : existing + incoming
                        return CatalogCollectionSupport.uniqued(ordered, by: \.id)
                    }
                    let merged = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                    guard generation == requestGeneration, requestedPage == nextPage, !Task.isCancelled else { return }
                    let previousTrackCount = detailPageTrackIDs.count
                    detailPageTrackIDs.formUnion(page.items.map(\.id))
                    let madeProgress = detailPageTrackIDs.count > previousTrackCount
                    tracks = merged
                    tracksRevision = UUID()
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

            let existing = tracks, incoming = page.tracks, albumID = album.id
            let work = Task.detached(priority: .userInitiated) {
                let matching = incoming.filter { $0.albumSnapshot?.id == albumID }
                return CatalogCollectionSupport.uniqued(existing + matching, by: \.id)
            }
            let merged = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard generation == requestGeneration, requestedPage == nextPage, !Task.isCancelled else { return }
            let previousTrackCount = detailPageTrackIDs.count
            detailPageTrackIDs.formUnion(page.tracks.map(\.id))
            let madeProgress = detailPageTrackIDs.count > previousTrackCount
            tracks = merged
            tracksRevision = UUID()
            nextPage = requestedPage + 1
            hasMore = page.hasMore && madeProgress
            hasLoadedInitialPage = true
        }
    }

    @MainActor
    private func seedFromCurrentSearch(generation: UUID) async {
        guard let seed = search.remoteResults.first(where: { $0.source == album.source })
        else { return }
        let albumID = album.id
        let work = Task.detached(priority: .userInitiated) { seed.tracks.filter { $0.albumSnapshot?.id == albumID } }
        let seeded = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard generation == requestGeneration, !Task.isCancelled else { return }
        tracks = seeded
        tracksRevision = UUID()
        hasLoadedInitialPage = !tracks.isEmpty
    }
}
