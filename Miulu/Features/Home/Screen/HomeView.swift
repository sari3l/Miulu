import SwiftUI
import SwiftData

struct HomeView: View {
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(MusicDiscoveryStore.self) private var discovery
    @Environment(\.modelContext) private var modelContext
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] {
        libraryRead.playlistsByName.filter { $0.ownership != .local || $0.source != .mock || $0.kind != .recentlyPlayed }
    }
    private var recentEntries: [LibraryEntryValue] { libraryRead.recentEntries }
    private var favoriteEntries: [LibraryEntryValue] { libraryRead.favoriteEntries }
    private var favoriteAlbums: [LibraryAlbumValue] { libraryRead.favoriteAlbums }
#if os(macOS)
    private var albumRecords: [LibraryAlbumValue] { libraryRead.albums }
#endif
    @State private var recommendations = HomeRecommendationContent()
    @State private var appleMusicAccess = AppleMusicAccess.shared
    @Environment(MusicExperimentStore.self) private var experiments
    @State private var playbackErrorMessage = ""
    @State private var isShowingPlaybackError = false
    @Environment(SearchState.self) private var search
    private var favoriteArtists: [LibraryArtistValue] { libraryRead.favoriteArtists }
    @State private var editorial = HomeEditorialContent()
    @State private var artistContent = HomeArtistContent()
    @State private var artistProfileGeneration = UUID()
    @State private var isPreparingArtistProfile = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
#if os(macOS)
                HomeHeader()
#elseif os(iOS)
                MobileMusicPageHeader(title: "主页")
                    .padding(.horizontal, 20)
#elseif !os(iOS)
                Text(greeting)
                    .font(.largeTitle.weight(.bold))
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
#endif

                if showsDiscoveryUnavailable {
                    discoveryUnavailableContent
                } else {
                    if let picks = editorial.sections.first {
                        HomeEditorialSectionView(section: picks, retry: retryEditorial)
                    }
                    HomeRecentlyPlayedContainer()
                    HomeListeningSection()
                    featuredSection

                    if let scene = editorial.sections.dropFirst().first {
                        HomeEditorialSectionView(section: scene, retry: retryEditorial)
                    }

                    if !homePlaylists.isEmpty {
                        Shelf(title: "你的歌单", items: homePlaylists) { playlist in
                            LibraryPlayablePlaylistCard(playlist: playlist)
                        }
                    }
                    HomeArtistSections(content: artistContent) {
                        Task { await loadArtistContent(forceRefresh: true) }
                    }
                    ForEach(editorial.sections.dropFirst(2)) { section in
                        HomeEditorialSectionView(section: section, retry: retryEditorial)
                    }
#if os(macOS)
                    PublicMusicDiscoveryView(sections: [.newReleases, .newAlbums])
                    HomeAlbumsSection(albums: newestAlbums, playAlbum: play)
#endif
                }
            }
            .padding(.bottom, 20)
        }
        .task(id: discovery.sources) { await editorial.load(using: discovery) }
#if os(iOS)
        .onChange(of: widgetRecommendationIDs, initial: true) {
            let personal = featuredRecommendations
            let publicPlaylists = editorial.sections.flatMap(\.playlists)
            guard !personal.isEmpty || !editorial.sections.isEmpty else { return }
            guard !personal.isEmpty || !publicPlaylists.isEmpty || !editorial.sections.contains(where: \.isLoading) else { return }
            MiuluWidgetPublisher.shared.publishRecommendations(personal, editorial: publicPlaylists)
        }
#endif
        .task(id: hasArtistSignals) { await loadArtistContent() }
        .refreshable {
            async let publicContent: Void = editorial.load(using: discovery, forceRefresh: true)
            async let personalContent: Void = loadArtistContent(forceRefresh: true)
            _ = await (publicContent, personalContent)
        }
#if DEBUG
        .task {
            // Full-library diagnostics are opt-in and never a body/task ID.
            if ProcessInfo.processInfo.environment["MIULU_HOME_DIAGNOSTICS"] == "1" {
                CatalogResponseDiagnostics.homeLibrarySnapshot(diagnostics)
            }
        }
#endif
        .task(id: recommendationTaskID(for: .netease)) {
            await loadRecommendations(
                for: .netease,
                accountID: neteaseAccountID,
                sessionVersion: accounts.sessionVersion(for: .netease)
            )
        }
        .task(id: recommendationTaskID(for: .qq)) {
            await loadRecommendations(
                for: .qq,
                accountID: qqAccountID,
                sessionVersion: accounts.sessionVersion(for: .qq)
            )
        }
        .task(id: recommendationTaskID(for: .appleMusic)) {
            await loadRecommendations(for: .appleMusic, accountID: recommendationAccountID(for: .appleMusic),
                                      sessionVersion: accounts.sessionVersion(for: .appleMusic))
        }
        .alert("无法播放列表", isPresented: $isShowingPlaybackError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(playbackErrorMessage)
        }
#if os(macOS)
        .navigationTitle("")
#else
        .navigationTitle("主页")
#endif
    }

    private var discoveryUnavailableContent: some View {
        VStack(spacing: 16) {
            Image("MiuluSymbol")
                .resizable().scaledToFit()
                .frame(width: 80, height: 80)
                .accessibilityHidden(true)
            Text("暂时没有可浏览的音乐").font(.title3.bold())
            Text("请稍后重试，也可以前往搜索发现音乐。")
                .font(.subheadline).foregroundStyle(.secondary)
            Button("重新加载", action: retryEditorial)
                .buttonStyle(.bordered)
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, minHeight: 360)
    }

    private var showsDiscoveryUnavailable: Bool {
#if os(macOS)
        // The desktop page also has independent release feeds. A themed-playlist
        // failure must not cover those feeds or prevent scrolling to their retry.
        return false
#else
        guard !isPreparingArtistProfile, personalizedRecommendationSources.isEmpty, featuredRecommendations.isEmpty,
              recentEntries.isEmpty, homePlaylists.isEmpty,
              artistContent.profile.interests.isEmpty else { return false }
        return editorial.isUnavailable
#endif
    }

#if os(iOS)
    private var widgetRecommendationIDs: [String] {
        featuredRecommendations.map { "\($0.id)|\($0.title)|\($0.artworkURL ?? "")" }
            + editorial.sections.flatMap(\.playlists).map { "\($0.id)|\($0.title)|\($0.artworkURL ?? "")" }
    }
#endif

    // Observe only the first signal arriving, not every play-count tick.
    private var hasArtistSignals: Bool {
        !recentEntries.isEmpty || !favoriteArtists.isEmpty || !favoriteEntries.isEmpty || !favoriteAlbums.isEmpty
    }

    private func loadArtistContent(forceRefresh: Bool = false) async {
        let generation = UUID()
        artistProfileGeneration = generation
        isPreparingArtistProfile = true
        defer { if generation == artistProfileGeneration { isPreparingArtistProfile = false } }
        guard let profile = try? await HomeArtistProfile.snapshotAsync(
            recent: recentEntries, favoriteArtists: favoriteArtists,
            favoriteEntries: favoriteEntries, albums: favoriteAlbums, library: libraryRead
        ), !Task.isCancelled, generation == artistProfileGeneration else { return }
        await artistContent.load(profile: profile, using: search, forceRefresh: forceRefresh)
    }

    private func retryEditorial() {
        Task { await editorial.load(using: discovery, forceRefresh: true) }
    }

    private var featuredRecommendations: [HomeFeaturedRecommendation] {
        HomeDiscoveryComposer.featuredRecommendations(
            playlists: playlists,
            recentTracks: [],
            albums: [],
            tracks: [],
            recommendationStates: activeRecommendationStates,
            loggedInSources: personalizedRecommendationSources,
            includeLibraryFallback: false
        )
    }

    private var homePlaylists: [LibraryPlaylistValue] {
        playlists.filter {
            $0.kind != .recentlyPlayed && $0.kind != .radio
                && ($0.kind != .favorites || !$0.entryIDs.isEmpty)
        }
            .sorted { lhs, rhs in
                if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
                return HomeDiscoveryComposer.playlistCreationOrder(lhs, rhs)
            }
    }

    private var featuredSection: some View {
        HomeFeaturedSection(
            items: featuredRecommendations,
            loggedInSources: personalizedRecommendationSources,
            recommendationStates: activeRecommendationStates,
            retryRecommendations: retryRecommendations,
            playPlaylist: play, playTrack: play, playAlbum: play,
            playRemotePlaylist: play, playTrackQueue: playRecommendationQueue,
            title: "为你推荐",
            subtitle: "来自你的音乐账号"
        )
    }

    private var personalizedRecommendationSources: [CatalogSource] {
        [CatalogSource.appleMusic, .qq, .netease].filter {
            recommendationAccountID(for: $0) != nil
        }
    }

    private var activeRecommendationStates: [
        CatalogSource: HomeSourceRecommendationState
    ] {
        Dictionary(uniqueKeysWithValues: personalizedRecommendationSources.map { source in
            var state = recommendationState(for: source)
            // QQ's track response is its public new-song feed, not a personal mix.
            if source == .qq {
                state.tracks = []
                if state.phase == .loaded && state.playlists.isEmpty { state.phase = .empty }
            }
            return (source, state)
        })
    }

#if os(macOS)
    private var newestAlbums: [Album] {
        func hasArtwork(_ reference: String?) -> Bool {
            reference?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        return Array(
            albumRecords
                .filter { album in
                    album.trackIDs.contains { libraryRead.tracksByID[$0]?.isInLibrary == true }
                        && (hasArtwork(album.artworkURL) || album.trackIDs.contains { hasArtwork(libraryRead.tracksByID[$0]?.artworkURL) })
                }
                .sorted { lhs, rhs in
                    let lhsDate = lhs.releaseDate ?? lhs.addedAt
                    let rhsDate = rhs.releaseDate ?? rhs.addedAt
                    if lhsDate != rhsDate { return lhsDate > rhsDate }
                    return lhs.localID.uuidString < rhs.localID.uuidString
                }
                .prefix(12).map { $0.projection(in: libraryRead, includeTracks: true) }
        )
    }

#endif

    private var neteaseAccountID: String? {
        accounts.account(for: .netease)?.id
    }

    private var qqAccountID: String? {
        accounts.account(for: .qq)?.id
    }

#if DEBUG
    private var diagnostics: [HomeSourceDiagnostic] {
        let trackRecords = libraryRead.tracks
        let albumRecords = libraryRead.albums
        return HomeSourceDiagnostic.make(
            playlists: playlists,
            tracks: trackRecords.filter(\.isInLibrary).map { $0.projection(in: libraryRead) },
            albums: albumRecords.filter { $0.trackIDs.contains { libraryRead.tracksByID[$0]?.isInLibrary == true } }.map { $0.projection(in: libraryRead) }
        )
    }

#endif

    private func play(_ track: Track) {
        let recentPlaylist = recentPlaylistForPlayback()
        let recentTracks = recentPlaylist?.orderedTracks(in: libraryRead) ?? []
        let sameSourceRecentTracks = recentTracks.filter { $0.source == track.source }
        let queue = sameSourceRecentTracks.contains(where: { $0.localID == track.localID })
            ? sameSourceRecentTracks
            : [track]
        player.play(
            track,
            in: queue,
            context: modelContext,
            originPlaylist: queue.count > 1 ? recentPlaylist : nil
        )
    }

    private func recentPlaylistForPlayback() -> LibraryPlaylistValue? {
        libraryRead.playlists.filter { $0.ownership == .local && $0.source == .mock && $0.kind == .recentlyPlayed }
            .min { $0.createdAt < $1.createdAt }
    }

    private func play(_ album: Album) {
        let queue = album.orderedTracks.filter { track in
            !track.playbackID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || track.streamURL?.isEmpty == false
        }
        guard let first = queue.first else { return }
        player.play(
            first,
            in: queue,
            context: modelContext,
            originAlbum: album
        )
    }

    private func play(_ playlist: LibraryPlaylistValue) {
        if player.queueOriginPlaylistID == playlist.localID {
            if !player.isPlaying, player.progress >= 0.999 {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        let intent = player.beginPlaybackIntent()
        Task { @MainActor in
            do {
                if playlist.ownership == .account,
                   playlist.entryIDs.isEmpty || playlist.lastSyncedAt == nil {
                    try await library.refreshAccountPlaylist(
                        playlist,
                        context: modelContext,
                        forceRefresh: true
                    )
                }
                let snapshot = LibraryReadStore.shared(in: modelContext).snapshot
                guard let id = snapshot.resolve(.playlist, id: playlist.localID), let current = snapshot.playlistsByID[id] else { throw CancellationError() }
                let queue = current.orderedTracks(in: snapshot)
                guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else { return }
                guard let first = queue.first else {
                    throw MusicServiceError.streamUnavailable
                }
                player.play(
                    first,
                    in: queue,
                    context: modelContext,
                    originPlaylist: playlist,
                    playbackIntent: intent
                )
            } catch is CancellationError {
                return
            } catch {
                guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else { return }
                playbackErrorMessage = error.localizedDescription
                isShowingPlaybackError = true
            }
        }
    }

    private func playRecommendationQueue(
        source: CatalogSource,
        tracks: [Track]
    ) {
        guard let first = tracks.first else { return }
        let originTitle = HomeFeaturedRecommendation(
            trackQueue: tracks,
            source: source
        ).queueOriginTitle
        player.play(
            first,
            in: tracks,
            context: modelContext,
            originTitle: originTitle
        )
    }

    private func play(_ playlist: MusicPlaylistSnapshot, intent: PlaybackIntent) async throws {
        let snapshots = try await accounts.playlistTracks(for: playlist)
        try Task.checkCancellation()
        guard player.isCurrentPlaybackIntent(intent) else { throw CancellationError() }
        let queue = importTracks(snapshots)
        guard let first = queue.first else {
            throw MusicServiceError.streamUnavailable
        }
        player.play(
            first,
            in: queue,
            context: modelContext,
            originRemotePlaylistID: playlist.id,
            originTitle: playlist.title,
            playbackIntent: intent
        )
    }

    private func retryRecommendations(for source: CatalogSource) {
        Task {
            await loadRecommendations(
                for: source,
                accountID: recommendationAccountID(for: source),
                sessionVersion: accounts.sessionVersion(for: source),
                forceRefresh: true
            )
        }
    }

    private func loadRecommendations(
        for source: CatalogSource,
        accountID: String?,
        sessionVersion: UInt64,
        forceRefresh: Bool = false
    ) async {
        await recommendations.load(for: source, accountID: accountID, sessionVersion: sessionVersion,
            isCurrentContext: {
                recommendationAccountID(for: source) == accountID
                    && accounts.sessionVersion(for: source) == sessionVersion
            }, fetch: {
                if source == .appleMusic { return try await AppleMusicCatalog.recommendations() }
                return try await accounts.homeRecommendations(for: source, forceRefresh: forceRefresh)
            })
    }

    private func recommendationState(for source: CatalogSource) -> HomeSourceRecommendationState {
        recommendations.state(for: source, accountID: recommendationAccountID(for: source),
                              sessionVersion: accounts.sessionVersion(for: source))
    }

    private func recommendationAccountID(for source: CatalogSource) -> String? {
        if source == .appleMusic {
            return experiments.appleMusicEnabled ? appleMusicAccess.recommendationSessionID : nil
        }
        return accounts.account(for: source)?.id
    }

    private func recommendationTaskID(for source: CatalogSource) -> String {
        let accountID = recommendationAccountID(for: source) ?? "signed-out"
        return "\(accountID):\(accounts.sessionVersion(for: source))"
    }

    private func importTracks(_ snapshots: [MusicTrackSnapshot]) -> [Track] {
        var imported: [Track] = []
        for snapshot in snapshots {
            let track = CatalogSearchImporter.transientTrack(from: snapshot)
            let playbackID = track.playbackID
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !playbackID.isEmpty || track.streamURL?.isEmpty == false else { continue }
            imported.append(track)
        }
        return imported
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "早上好"
        case 12..<18: "下午好"
        default: "晚上好"
        }
    }
}
