import SwiftUI
import SwiftData

struct HomeView: View {
    @Environment(PlayerController.self) private var player
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @Query(sort: \Track.addedAt, order: .reverse) private var tracks: [Track]
    @Query(sort: \Album.addedAt, order: .reverse) private var albums: [Album]
    @State private var neteaseRecommendationPhase: HomeRecommendationLoadPhase = .idle
    @State private var neteaseRecommendationPlaylists: [HomeRecommendedPlaylist] = []
    @State private var neteaseDailyTracks: [Track] = []
    @State private var loadedNeteaseAccountID: String?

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
                    playTrack: play,
                    playAlbum: play
                )

                HomeNeteaseRecommendationsSection(
                    isLoggedIn: neteaseAccountID != nil,
                    phase: neteaseRecommendationPhase,
                    playlists: neteaseRecommendationPlaylists,
                    dailyTracks: neteaseDailyTracks,
                    retry: retryNeteaseRecommendations,
                    playPlaylist: play,
                    playTrack: playDailyRecommendation
                )

                HomeRecentlyPlayedSection(
                    tracks: recentTracks,
                    playlistID: recentPlaylist?.localID,
                    playTrack: play
                )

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
            .padding(.bottom, 110)
        }
#if DEBUG
        .task(id: diagnosticFingerprint) {
            CatalogResponseDiagnostics.homeLibrarySnapshot(diagnostics)
        }
#endif
        .task(id: neteaseAccountID) {
            await loadNeteaseRecommendations(for: neteaseAccountID)
        }
#if os(macOS)
        .navigationTitle("")
#else
        .navigationTitle("主页")
#endif
    }

    private var featuredRecommendations: [HomeDiscoveryItem] {
        HomeDiscoveryComposer.featuredRecommendations(
            playlists: playlists,
            recentTracks: recentTracks,
            albums: albums,
            tracks: tracks
        )
    }

    private var sourceSections: [HomeMusicServiceCollection] {
        HomeDiscoveryComposer.musicServiceCollections(
            playlists: playlists,
            recentTracks: recentTracks,
            albums: albums,
            tracks: tracks
        )
    }

    private var recentPlaylist: Playlist? {
        playlists
            .filter {
                $0.ownership == .local
                    && $0.source == .mock
                    && $0.kind == .recentlyPlayed
            }
            .min { $0.createdAt < $1.createdAt }
    }

    private var recentTracks: [Track] {
        recentPlaylist?.orderedEntries.compactMap(\.track) ?? []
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

    private func play(_ album: Album) {
        let queue = album.orderedTracks.filter { track in
            !track.playbackID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || track.streamURL?.isEmpty == false
        }
        guard let first = queue.first else { return }
        player.play(first, in: queue, context: modelContext)
    }

    private func playDailyRecommendation(_ track: Track) {
        player.play(track, in: neteaseDailyTracks, context: modelContext)
    }

    private func play(_ playlist: MusicPlaylistSnapshot) async throws {
        let snapshots = try await accounts.playlistTracks(for: playlist)
        let queue = try importTracks(snapshots)
        guard let first = queue.first else {
            throw MusicServiceError.streamUnavailable
        }
        try modelContext.save()
        player.play(first, in: queue, context: modelContext)
    }

    private func retryNeteaseRecommendations() {
        Task {
            await loadNeteaseRecommendations(
                for: neteaseAccountID,
                forceRefresh: true
            )
        }
    }

    private func loadNeteaseRecommendations(
        for accountID: String?,
        forceRefresh: Bool = false
    ) async {
        guard let accountID else {
            loadedNeteaseAccountID = nil
            neteaseRecommendationPlaylists = []
            neteaseDailyTracks = []
            neteaseRecommendationPhase = .idle
            return
        }

        if loadedNeteaseAccountID != accountID {
            loadedNeteaseAccountID = accountID
            neteaseRecommendationPlaylists = []
            neteaseDailyTracks = []
            neteaseRecommendationPhase = .idle
        }
        guard neteaseRecommendationPhase != .loading else { return }

        neteaseRecommendationPhase = .loading
        do {
            let recommendations = try await accounts.homeRecommendations(
                for: .netease,
                forceRefresh: forceRefresh
            )
            try Task.checkCancellation()
            let importedTracks = try importTracks(Array(recommendations.tracks.prefix(30)))
            try modelContext.save()
            guard neteaseAccountID == accountID else { return }

            neteaseRecommendationPlaylists = recommendations.playlists.map {
                HomeRecommendedPlaylist(snapshot: $0)
            }
            neteaseDailyTracks = importedTracks
            neteaseRecommendationPhase = neteaseRecommendationPlaylists.isEmpty
                && neteaseDailyTracks.isEmpty
                ? .empty
                : .loaded
        } catch is CancellationError {
            return
        } catch {
            guard neteaseAccountID == accountID else { return }
            neteaseRecommendationPhase = .failed(error.localizedDescription)
        }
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

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "早上好"
        case 12..<18: "下午好"
        default: "晚上好"
        }
    }
}
