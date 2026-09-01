import SwiftData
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
                } else if !hasLoadedInitialPage, let errorMessage {
                    initialErrorState(errorMessage)
                } else if matchingTracks.isEmpty && matchingAlbums.isEmpty {
                    ContentUnavailableView(
                        "没有找到艺人内容",
                        systemImage: "music.mic",
                        description: Text("当前音乐服务没有返回这个艺人的歌曲或专辑。")
                    )
                    .frame(maxWidth: .infinity, minHeight: 260)
                } else {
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

                paginationStatus
            }
#if os(macOS)
            .padding(.bottom, 18)
#else
            .padding(.vertical, 18)
#endif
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
        .frame(maxWidth: .infinity, minHeight: 260)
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
                catalogTracks = uniqued(
                    catalogTracks + content.tracks.items,
                    by: \.id
                )
                catalogAlbums = uniqued(
                    catalogAlbums + content.albums.items,
                    by: \.id
                )
                catalogArtists = uniqued(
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
        catalogTracks = uniqued(catalogTracks + page.tracks, by: \.id)
        catalogArtists = uniqued(catalogArtists + page.artists, by: \.id)
        catalogAlbums = uniqued(catalogAlbums + page.albums, by: \.id)
        rebuildDerivedContent()

        nextPage = requestedPage + 1
        hasMore = page.hasMore && trackProgress
        hasLoadedInitialPage = true
    }

    @MainActor
    private func rebuildDerivedContent() {
        if usesNativeJooxDetail {
            matchingTracks = catalogTracks
            matchingAlbums = uniqued(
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
        matchingAlbums = uniqued(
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

struct CatalogAlbumDetailView: View {
    let album: MusicAlbumSnapshot

    @Environment(SearchState.self) private var search
    @State private var tracks: [MusicTrackSnapshot] = []
    @State private var detailPageTrackIDs: Set<MusicTrackSnapshot.ID> = []
    @State private var nextPage = 1
    @State private var hasMore = true
    @State private var hasLoadedInitialPage = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var requestGeneration = UUID()
    @State private var loadTask: Task<Void, Never>?

    private var usesNativeJooxDetail: Bool {
        album.source == .joox
            && !album.providerID.isEmpty
            && !album.providerID.hasPrefix("display:")
    }

    var body: some View {
        let layout = PlaylistTrackLayout(content: .album, ownership: .account)
        List {
            CatalogAlbumHeroHeader(album: album, tracks: tracks)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            if !tracks.isEmpty {
                PlaylistTrackColumnHeader(layout: layout)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            ForEach(tracks) { track in
                CatalogAlbumTrackRow(
                    track: track,
                    playbackQueue: tracks,
                    layout: layout
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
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
            } else if let errorMessage, tracks.isEmpty {
                VStack(spacing: 12) {
                    ContentUnavailableView(
                        "专辑歌曲加载失败",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                    retryButton
                }
                .frame(maxWidth: .infinity, minHeight: 260)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if hasLoadedInitialPage, tracks.isEmpty {
                ContentUnavailableView(
                    "没有找到专辑歌曲",
                    systemImage: "square.stack",
                    description: Text("当前音乐服务没有返回这张专辑的歌曲。")
                )
                .frame(maxWidth: .infinity, minHeight: 260)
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
        .navigationTitle(album.title)
        .task(id: album.id) {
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

        if usesNativeJooxDetail {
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
                    tracks = uniqued(tracks + page.items, by: \.id)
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
            tracks = uniqued(tracks + matching, by: \.id)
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

struct ArtistHeroHeader: View {
    let name: String
    let artworkSeed: String
    let artworkURL: String?
    let sourceName: String?
    let tracks: [Track]
    let remoteTracks: [MusicTrackSnapshot]

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appTheme) private var appTheme
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkView(
                seed: artworkSeed,
                url: artworkURL,
                cornerRadius: 0,
                showsNote: false,
                targetSize: 1200
            )
            .frame(maxWidth: .infinity)
            .frame(height: 320)
            .clipped()
            .backgroundExtensionEffect()
            .overlay {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.68)],
                    startPoint: .center,
                    endPoint: .bottom
                )
            }

            HStack(alignment: .bottom, spacing: 14) {
                Button(action: play) {
                    Image(systemName: "play.fill")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(appTheme.tint, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(tracks.isEmpty && remoteTracks.isEmpty)
                .accessibilityLabel("播放\(name)的歌曲")

                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(.white)
                    if let sourceName {
                        Text(sourceName)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.78))
                    }
                }
            }
            .padding(24)
        }
        .accessibilityElement(children: .contain)
        .alert("播放失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func play() {
        if let first = tracks.first {
            player.play(first, in: tracks, context: modelContext)
            return
        }
        guard !remoteTracks.isEmpty else { return }
        do {
            let queue = try remoteTracks.map {
                try CatalogSearchImporter.track(from: $0, in: modelContext)
            }
            guard let first = queue.first else { return }
            try modelContext.save()
            player.play(first, in: queue, context: modelContext)
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}

struct LocalTopTracksSection: View {
    let title: String
    let tracks: [Track]
    let destination: Route

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: destination) {
                SectionTitleLabel(title: title)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(58), spacing: 6), count: 3),
                    spacing: 18
                ) {
                    ForEach(tracks.prefix(24)) { track in
                        LocalCompactTrackCell(track: track, playbackQueue: tracks)
                            .frame(width: 330)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 4)
            }
        }
    }
}

struct CatalogTopTracksSection: View {
    let title: String
    let tracks: [MusicTrackSnapshot]
    let destination: Route

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: destination) {
                SectionTitleLabel(title: title)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(58), spacing: 6), count: 3),
                    spacing: 18
                ) {
                    ForEach(tracks.prefix(24)) { track in
                        CatalogCompactTrackCell(track: track)
                            .frame(width: 330)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 4)
            }
        }
    }
}

struct LocalAlbumGridSection: View {
    let title: String
    let albums: [Album]

    var body: some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, 20)

                ResponsiveMediaGrid(
                    items: Array(albums.prefix(4)),
                    minimumCardWidth: 190,
                    maximumColumns: 4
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
                .padding(.horizontal, 20)
            }
        }
    }
}

struct CatalogAlbumGridSection: View {
    let title: String
    let albums: [MusicAlbumSnapshot]

    var body: some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, 20)

                ResponsiveMediaGrid(
                    items: Array(albums.prefix(4)),
                    minimumCardWidth: 190,
                    maximumColumns: 4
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
                .padding(.horizontal, 20)
            }
        }
    }
}

struct TrackCollectionSummary: View {
    let trackCount: Int
    let totalDuration: TimeInterval

    var body: some View {
        Text(summaryText)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(
                .leading,
                PlaylistTrackColumnMetrics.outerHorizontalPadding
                    + PlaylistTrackColumnMetrics.favoriteWidth
                    + PlaylistTrackColumnMetrics.favoriteContentSpacing
                    + PlaylistTrackColumnMetrics.contentHorizontalPadding
            )
            .padding(
                .trailing,
                PlaylistTrackColumnMetrics.outerHorizontalPadding
            )
            .padding(.top, 32)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summaryText: String {
        let trackText = "\(max(0, trackCount)) 首歌曲"
        guard totalDuration.isFinite else { return trackText }

        let totalMinutes = Int((max(0, totalDuration) / 60).rounded())
        guard totalMinutes > 0 else { return trackText }
        guard totalMinutes > 60 else {
            return "\(trackText)，\(totalMinutes) 分钟"
        }

        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if minutes == 0 {
            return "\(trackText)，\(hours) 小时"
        }
        return "\(trackText)，\(hours) 小时 \(minutes) 分钟"
    }
}

struct RelatedArtistsSection: View {
    static let backgroundColor = Color.primary.opacity(0.04)

    var title = "相关艺人"
    let artists: [RelatedArtistItem]

    var body: some View {
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, 20)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(artists) { artist in
                            NavigationLink(value: artist.route) {
                                VStack(spacing: 8) {
                                    ArtworkView(
                                        seed: artist.artworkSeed,
                                        url: artist.artworkURL,
                                        cornerRadius: 999,
                                        showsNote: false,
                                        targetSize: 240
                                    )
                                    .frame(width: 116, height: 116)
                                    .overlay {
                                        if artist.artworkURL == nil {
                                            Image(systemName: "person.fill")
                                                .font(.system(size: 38, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.86))
                                                .accessibilityHidden(true)
                                        }
                                    }

                                    Text(artist.name)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text("\(artist.appearanceCount) 首歌曲")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 124)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                }
            }
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct RelatedArtistItem: Identifiable {
    let id: String
    let name: String
    let artworkURL: String?
    let artworkSeed: String
    let appearanceCount: Int
    let route: Route

    static func localArtists(in tracks: [Track]) -> [RelatedArtistItem] {
        struct Accumulator {
            var count: Int
            var localArtist: Artist?
            var source: CatalogSource
            var artworkURL: String?
        }

        var values: [String: Accumulator] = [:]
        var names: [String: String] = [:]

        for track in tracks {
            var candidates: [(name: String, artist: Artist?, artwork: String?)] = []
            if !track.artists.isEmpty {
                candidates.append(contentsOf: track.artists.map {
                    ($0.name, $0, $0.pictureID)
                })
            } else if let artist = track.album?.artist {
                candidates.append((artist.name, artist, artist.pictureID))
            } else {
                candidates.append(contentsOf: track.artistNames.map {
                    ($0, nil, nil)
                })
            }

            var seenInTrack: Set<String> = []
            for candidate in candidates {
                let trimmed = candidate.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let key = "\(track.source.rawValue):\(normalized(trimmed))"
                guard seenInTrack.insert(key).inserted else { continue }
                names[key] = trimmed
                let existing = values[key]
                values[key] = Accumulator(
                    count: (existing?.count ?? 0) + 1,
                    localArtist: existing?.localArtist ?? candidate.artist,
                    source: track.source,
                    artworkURL: existing?.artworkURL ?? candidate.artwork
                )
            }
        }

        return values.map { key, value in
            let name = names[key] ?? "未知艺人"
            if let localArtist = value.localArtist,
               !localArtist.providerID.hasPrefix("search-track:") {
                return RelatedArtistItem(
                    id: key,
                    name: name,
                    artworkURL: localArtist.pictureID,
                    artworkSeed: artistArtworkSeed(localArtist),
                    appearanceCount: value.count,
                    route: .artist(localArtist.localID)
                )
            }
            let snapshot = MusicArtistSnapshot(
                source: value.source,
                providerID: value.localArtist?.providerID
                    ?? "display:\(normalized(name))",
                name: name,
                artworkURL: value.localArtist?.pictureID ?? value.artworkURL
            )
            return RelatedArtistItem(
                id: key,
                name: name,
                artworkURL: value.localArtist?.pictureID ?? value.artworkURL,
                artworkSeed: key,
                appearanceCount: value.count,
                route: .catalogArtist(snapshot)
            )
        }
        .sorted {
            $0.appearanceCount == $1.appearanceCount
                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                : $0.appearanceCount > $1.appearanceCount
        }
    }

    static func catalogArtists(in tracks: [MusicTrackSnapshot]) -> [RelatedArtistItem] {
        var snapshots: [CatalogEntityID: MusicArtistSnapshot] = [:]
        var counts: [CatalogEntityID: Int] = [:]
        for track in tracks {
            for artist in uniqued(track.artistSnapshots, by: \.id) {
                snapshots[artist.id] = artist
                counts[artist.id, default: 0] += 1
            }
        }
        return snapshots.values.map { artist in
            RelatedArtistItem(
                id: "\(artist.source.rawValue):\(artist.providerID)",
                name: artist.name,
                artworkURL: artist.artworkURL,
                artworkSeed: artist.providerID,
                appearanceCount: counts[artist.id, default: 0],
                route: .catalogArtist(artist)
            )
        }
        .sorted {
            $0.appearanceCount == $1.appearanceCount
                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                : $0.appearanceCount > $1.appearanceCount
        }
    }

    static func catalogCollaborators(
        in tracks: [MusicTrackSnapshot],
        excluding artist: MusicArtistSnapshot
    ) -> [RelatedArtistItem] {
        catalogArtists(in: tracks).filter { item in
            if !artist.providerID.hasPrefix("display:") {
                return item.id != "\(artist.source.rawValue):\(artist.providerID)"
            }
            return normalized(item.name) != normalized(artist.name)
        }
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
    return normalized(candidate.name) == normalized(target.name)
}

private struct SectionTitleLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 7) {
            Text(title)
                .font(.title2.weight(.bold))
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

private struct LocalCompactTrackCell: View {
    let track: Track
    let playbackQueue: [Track]

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        Button {
            player.play(track, in: playbackQueue, context: modelContext)
        } label: {
            HStack(spacing: 10) {
                ArtworkView(
                    seed: track.coverSeed,
                    url: track.coverURL,
                    cornerRadius: 5,
                    showsNote: false,
                    targetSize: 54
                )
                .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(track.albumName.isEmpty ? track.artistName : track.albumName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放\(track.name)")
    }
}

private struct CatalogCompactTrackCell: View {
    let track: MusicTrackSnapshot

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        Button(action: play) {
            HStack(spacing: 10) {
                ArtworkView(
                    seed: track.id,
                    url: track.artworkReference,
                    cornerRadius: 5,
                    showsNote: false,
                    targetSize: 54
                )
                .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(track.album.isEmpty ? track.artistName : track.album)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放\(track.title)")
    }

    private func play() {
        do {
            let imported = try CatalogSearchImporter.track(from: track, in: modelContext)
            try modelContext.save()
            player.play(imported, context: modelContext)
        } catch {
            modelContext.rollback()
        }
    }
}

private struct CatalogAlbumTrackRow: View {
    let track: MusicTrackSnapshot
    let playbackQueue: [MusicTrackSnapshot]
    let layout: PlaylistTrackLayout

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Query private var importedTracks: [Track]
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var isHovering = false
    @State private var errorMessage = ""
    @State private var isShowingError = false

    init(
        track: MusicTrackSnapshot,
        playbackQueue: [MusicTrackSnapshot],
        layout: PlaylistTrackLayout
    ) {
        self.track = track
        self.playbackQueue = playbackQueue
        self.layout = layout
        let sourceRaw = track.source.rawValue
        let playbackID = track.playbackID
        _importedTracks = Query(filter: #Predicate<Track> {
            $0.sourceRaw == sourceRaw && $0.playbackID == playbackID
        })
    }

    var body: some View {
        PlaylistTrackMetadataRow(
            artworkSeed: track.id,
            artworkURL: track.artworkReference,
            name: track.title,
            artistName: track.artistName,
            albumName: track.album,
            source: track.source,
            duration: track.duration,
            isFavorite: importedTracks.first?.isFavorite == true,
            layout: layout,
            isCurrent: isCurrent,
            isPlaying: isCurrent && player.isPlaying,
            isHovering: isHovering,
            play: play,
            togglePlayback: togglePlayback,
            restart: restart,
            toggleFavorite: toggleFavorite
        )
        .overlay(alignment: .trailing) {
            actionsMenuButton
                .padding(
                    .trailing,
                    PlaylistTrackColumnMetrics.outerHorizontalPadding
                        + PlaylistTrackColumnMetrics.contentHorizontalPadding
                )
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .contextMenu { contextMenu }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var isCurrent: Bool {
        player.currentTrack?.source == track.source
            && player.currentTrack?.playbackID == track.playbackID
    }

    private var actionsMenuButton: some View {
        Menu {
            contextMenu
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(isCurrent ? Color.white : Color.primary)
                .frame(
                    width: PlaylistTrackColumnMetrics.actionsWidth,
                    height: 28
                )
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多歌曲操作")
        .accessibilityLabel("更多歌曲操作")
        .accessibilityValue(track.title)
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
                importedTracks.first?.isFavorite == true ? "取消喜欢" : "喜欢",
                systemImage: importedTracks.first?.isFavorite == true
                    ? "heart.slash"
                    : "heart"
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

    private var addDestinations: [Playlist] {
        if let importedTrack = importedTracks.first {
            return library.eligibleDestinations(
                for: importedTrack,
                playlists: playlists
            )
        }
        return playlists.filter { playlist in
            playlist.canAddTracks
                && playlist.kind == .playlist
                && (playlist.ownership == .local || playlist.source == track.source)
        }
    }

    private func play() {
        do {
            let queue = try resolvedQueue()
            guard let imported = queue.first(where: {
                $0.source == track.source && $0.playbackID == track.playbackID
            }) else { return }
            try modelContext.save()
            player.play(imported, in: queue, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func togglePlayback() {
        if isCurrent {
            player.toggle()
        } else {
            play()
        }
    }

    private func restart() {
        if isCurrent {
            player.restartCurrentTrack()
        } else {
            play()
        }
    }

    private func playNext() {
        do {
            let imported = try resolvedTrack()
            try modelContext.save()
            player.playNext(imported, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func toggleFavorite() {
        do {
            let imported = try resolvedTrack()
            try library.toggleFavorite(imported, in: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func add(to playlist: Playlist) {
        Task { @MainActor in
            do {
                let imported = try resolvedTrack()
                try await library.add(imported, to: playlist, in: modelContext)
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func resolvedQueue() throws -> [Track] {
        try playbackQueue.map {
            try CatalogSearchImporter.track(from: $0, in: modelContext)
        }
    }

    private func resolvedTrack() throws -> Track {
        if let imported = importedTracks.first { return imported }
        return try CatalogSearchImporter.track(from: track, in: modelContext)
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

private struct CatalogAlbumHeroHeader: View {
    let album: MusicAlbumSnapshot
    let tracks: [MusicTrackSnapshot]

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        CollectionDetailHeader(
            hasTracks: !tracks.isEmpty,
            play: { play(tracks) },
            shuffle: { play(tracks.shuffled()) }
        ) {
            ArtworkView(
                seed: album.id.providerID,
                url: album.artworkURL,
                cornerRadius: 10,
                showsNote: false,
                targetSize: 900
            )
        } metadata: {
            VStack(alignment: .leading, spacing: 9) {
                Text(album.title)
                    .font(.largeTitle.weight(.bold))
                    .lineLimit(2)

                Text(album.artistNames.joined(separator: " / "))
                    .font(.title3)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    SourceBadge(source: album.source)

                    Text("\(tracks.count) 首")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .alert("无法播放专辑", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func play(_ snapshots: [MusicTrackSnapshot]) {
        guard !snapshots.isEmpty else { return }
        do {
            let queue = try snapshots.map {
                try CatalogSearchImporter.track(from: $0, in: modelContext)
            }
            guard let first = queue.first else { return }
            try modelContext.save()
            player.play(first, in: queue, context: modelContext)
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}

private func normalized(_ value: String) -> String {
    value
        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .split(whereSeparator: \.isWhitespace)
        .joined(separator: " ")
}

private func uniqued<Element, Key: Hashable>(
    _ elements: [Element],
    by key: KeyPath<Element, Key>
) -> [Element] {
    var seen: Set<Key> = []
    return elements.filter { seen.insert($0[keyPath: key]).inserted }
}
