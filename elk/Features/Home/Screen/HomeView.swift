import SwiftUI
import SwiftData

struct HomeView: View {
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @Query private var playlists: [Playlist]
    @Query(
        filter: #Predicate<Track> { $0.isInLibrary == true },
        sort: \Track.addedAt,
        order: .reverse
    ) private var tracks: [Track]
    @Query(
        filter: #Predicate<Album> { $0.isInLibrary == true },
        sort: \Album.addedAt,
        order: .reverse
    ) private var albums: [Album]
    @State private var recommendationStates: [
        CatalogSource: HomeSourceRecommendationState
    ] = [:]
    @State private var recentTrackSnapshot: [Track]?
    @State private var playbackErrorMessage = ""
    @State private var isShowingPlaybackError = false

    init() {
        let predicate = #Predicate<Playlist> {
            $0.ownershipRaw != "local"
                || $0.sourceRaw != "mock"
                || $0.kindRaw != "recentlyPlayed"
        }
        _playlists = Query(filter: predicate, sort: \Playlist.name)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
#if os(macOS)
                HomeHeader()
#else
                Text(greeting)
                    .font(.largeTitle.weight(.bold))
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
#endif

                HomeFeaturedSection(
                    items: featuredRecommendations,
                    loggedInSources: personalizedRecommendationSources,
                    recommendationStates: activeRecommendationStates,
                    retryRecommendations: retryRecommendations,
                    playPlaylist: play,
                    playTrack: play,
                    playAlbum: play,
                    playRemotePlaylist: play,
                    playTrackQueue: playRecommendationQueue
                )

                HomeRecentlyPlayedContainer()

                ForEach(sourceSections) { section in
                    HomeMusicServiceSection(
                        section: section,
                        playTrack: play,
                        playAlbum: play
                    )
                }

                HomeAlbumsSection(
                    albums: newestAlbums,
                    playAlbum: play
                )
            }
            .padding(.bottom, 20)
        }
#if DEBUG
        .task(id: diagnosticFingerprint) {
            CatalogResponseDiagnostics.homeLibrarySnapshot(diagnostics)
        }
#endif
        .task {
            captureRecentTrackSnapshot()
        }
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

    private var featuredRecommendations: [HomeFeaturedRecommendation] {
        HomeDiscoveryComposer.featuredRecommendations(
            playlists: playlists,
            recentTracks: recentTrackSnapshot ?? [],
            albums: albums,
            tracks: tracks,
            recommendationStates: activeRecommendationStates,
            loggedInSources: personalizedRecommendationSources
        )
    }

    private var personalizedRecommendationSources: [CatalogSource] {
        [CatalogSource.netease, .qq].filter {
            recommendationAccountID(for: $0) != nil
        }
    }

    private var activeRecommendationStates: [
        CatalogSource: HomeSourceRecommendationState
    ] {
        Dictionary(uniqueKeysWithValues: personalizedRecommendationSources.map {
            ($0, recommendationState(for: $0))
        })
    }

    private var sourceSections: [HomeMusicServiceCollection] {
        HomeDiscoveryComposer.musicServiceCollections(
            playlists: playlists,
            recentTracks: recentTrackSnapshot ?? [],
            albums: albums,
            tracks: tracks
        )
    }

    private var newestAlbums: [Album] {
        Array(
            albums
                .filter { HomeDiscoveryItem(album: $0).artworkURL != nil }
                .sorted { lhs, rhs in
                    let lhsDate = lhs.releaseDate ?? lhs.addedAt
                    let rhsDate = rhs.releaseDate ?? rhs.addedAt
                    if lhsDate != rhsDate { return lhsDate > rhsDate }
                    return lhs.localID.uuidString < rhs.localID.uuidString
                }
                .prefix(12)
        )
    }

    private var neteaseAccountID: String? {
        accounts.account(for: .netease)?.id
    }

    private var qqAccountID: String? {
        accounts.account(for: .qq)?.id
    }

    private var diagnostics: [HomeSourceDiagnostic] {
        HomeSourceDiagnostic.make(
            playlists: playlists,
            tracks: tracks,
            albums: albums
        )
    }

    private var diagnosticFingerprint: String {
        diagnostics.map(\.fingerprint).joined(separator: "|")
    }

    private func play(_ track: Track) {
        let recentPlaylist = recentPlaylistForPlayback()
        let recentTracks = recentPlaylist?.orderedEntries.compactMap(\.track) ?? []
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

    private func recentPlaylistForPlayback() -> Playlist? {
        var descriptor = FetchDescriptor<Playlist>(
            predicate: #Predicate {
                $0.ownershipRaw == "local"
                    && $0.sourceRaw == "mock"
                    && $0.kindRaw == "recentlyPlayed"
            },
            sortBy: [SortDescriptor(\Playlist.createdAt)]
        )
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    private func captureRecentTrackSnapshot() {
        guard recentTrackSnapshot == nil else { return }
        recentTrackSnapshot = recentPlaylistForPlayback()?
            .orderedEntries
            .compactMap(\.track) ?? []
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

    private func play(_ playlist: Playlist) {
        if player.queueOriginPlaylistID == playlist.localID {
            if !player.isPlaying, player.progress >= 0.999 {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        Task { @MainActor in
            do {
                if playlist.ownership == .account,
                   playlist.orderedTracks.isEmpty || playlist.lastSyncedAt == nil {
                    try await library.refreshAccountPlaylist(
                        playlist,
                        context: modelContext,
                        forceRefresh: true
                    )
                }
                let queue = playlist.orderedTracks
                guard let first = queue.first else {
                    throw MusicServiceError.streamUnavailable
                }
                player.play(
                    first,
                    in: queue,
                    context: modelContext,
                    originPlaylist: playlist
                )
            } catch is CancellationError {
                return
            } catch {
                modelContext.rollback()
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

    private func play(_ playlist: MusicPlaylistSnapshot) async throws {
        let snapshots = try await accounts.playlistTracks(for: playlist)
        let queue = try importTracks(snapshots)
        guard let first = queue.first else {
            throw MusicServiceError.streamUnavailable
        }
        try modelContext.save()
        player.play(
            first,
            in: queue,
            context: modelContext,
            originRemotePlaylistID: playlist.id,
            originTitle: playlist.title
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
        guard let accountID else {
            recommendationStates[source] = HomeSourceRecommendationState()
            return
        }

        var state = recommendationState(for: source)
        if state.loadedAccountID != accountID
            || state.loadedSessionVersion != sessionVersion {
            state = HomeSourceRecommendationState(
                loadedAccountID: accountID,
                loadedSessionVersion: sessionVersion
            )
        }
        guard state.phase != .loading else { return }

        state.phase = .loading
        recommendationStates[source] = state
        do {
            let recommendations = try await accounts.homeRecommendations(
                for: source,
                forceRefresh: forceRefresh
            )
            try Task.checkCancellation()
            guard recommendationAccountID(for: source) == accountID,
                  accounts.sessionVersion(for: source) == sessionVersion else {
                return
            }
            let importedTracks = transientTracks(Array(recommendations.tracks.prefix(30)))

            let playlists = recommendations.playlists.map(HomeRecommendedPlaylist.init)
            recommendationStates[source] = HomeSourceRecommendationState(
                phase: playlists.isEmpty && importedTracks.isEmpty ? .empty : .loaded,
                playlists: playlists,
                tracks: importedTracks,
                loadedAccountID: accountID,
                loadedSessionVersion: sessionVersion
            )
        } catch is CancellationError {
            return
        } catch {
            guard recommendationAccountID(for: source) == accountID,
                  accounts.sessionVersion(for: source) == sessionVersion else {
                return
            }
            var failedState = recommendationState(for: source)
            failedState.phase = .failed(error.localizedDescription)
            recommendationStates[source] = failedState
        }
    }

    private func recommendationState(
        for source: CatalogSource
    ) -> HomeSourceRecommendationState {
        guard let state = recommendationStates[source],
              state.loadedAccountID == recommendationAccountID(for: source),
              state.loadedSessionVersion == accounts.sessionVersion(for: source) else {
            return HomeSourceRecommendationState()
        }
        return state
    }

    private func recommendationAccountID(for source: CatalogSource) -> String? {
        accounts.account(for: source)?.id
    }

    private func recommendationTaskID(for source: CatalogSource) -> String {
        let accountID = recommendationAccountID(for: source) ?? "signed-out"
        return "\(accountID):\(accounts.sessionVersion(for: source))"
    }

    private func importTracks(_ snapshots: [MusicTrackSnapshot]) throws -> [Track] {
        var imported: [Track] = []
        for snapshot in snapshots {
            let track = try CatalogSearchImporter.track(from: snapshot, in: modelContext)
            let playbackID = track.playbackID
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !playbackID.isEmpty || track.streamURL?.isEmpty == false else { continue }
            imported.append(track)
        }
        return imported
    }

    private func transientTracks(_ snapshots: [MusicTrackSnapshot]) -> [Track] {
        snapshots.compactMap { snapshot in
            let playbackID = snapshot.playbackID
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !playbackID.isEmpty else { return nil }
            return Track(
                source: snapshot.source,
                providerID: snapshot.catalogID,
                playbackID: playbackID,
                providerType: snapshot.providerType,
                name: snapshot.title,
                artistNames: snapshot.artists,
                albumID: snapshot.albumSnapshot?.providerID,
                albumName: snapshot.album,
                pictureID: snapshot.artworkReference,
                lyricID: snapshot.lyricID,
                duration: snapshot.duration,
                isInLibrary: false
            )
        }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "早上好"
        case 12..<18: "下午好"
        default: "晚上好"
        }
    }
}
