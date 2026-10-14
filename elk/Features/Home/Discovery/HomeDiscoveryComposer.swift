import Foundation
#if DEBUG
import OSLog
#endif

enum HomeDiscoveryComposer {
    private static let featuredLimit = 12
    private static let recommendationLimitPerSource = 6
    private static let sourceSectionLimit = 12
    private static let visibleSources: [CatalogSource] = [.netease, .qq, .joox, .mock]

    static func featuredRecommendations(
        playlists: [LibraryPlaylistValue],
        recentTracks: [Track],
        albums: [Album],
        tracks: [Track],
        recommendationStates: [CatalogSource: HomeSourceRecommendationState],
        loggedInSources: [CatalogSource],
        includeLibraryFallback: Bool = true
    ) -> [HomeFeaturedRecommendation] {
        let sources = loggedInSources.reduce(into: [CatalogSource]()) { result, source in
            guard !result.contains(source) else { return }
            result.append(source)
        }
        let syncedPlaylistKeys = Set(
            playlists
                .filter { $0.ownership == .account }
                .compactMap { HomeFeaturedRecommendation.playlistDeduplicationKey($0) }
        )

        var queuedTrackKeys = Set<String>()
        var candidatesBySource: [CatalogSource: [HomeFeaturedRecommendation]] = [:]
        for source in sources {
            let state = recommendationStates[source] ?? HomeSourceRecommendationState()
            let queueTracks = uniqueRecommendationTracks(state.tracks)
            var candidates: [HomeFeaturedRecommendation] = []
            var seenIDs = Set<String>()
            var seenCatalogKeys = Set<String>()

            if !queueTracks.isEmpty {
                queueTracks.compactMap {
                    HomeFeaturedRecommendation.trackDeduplicationKey($0)
                }
                    .forEach { queuedTrackKeys.insert($0) }
                append(
                    HomeFeaturedRecommendation(trackQueue: queueTracks, source: source),
                    to: &candidates,
                    seenIDs: &seenIDs,
                    seenCatalogKeys: &seenCatalogKeys
                )
            }

            for playlist in state.playlists where candidates.count < recommendationLimitPerSource {
                let item = HomeFeaturedRecommendation(remotePlaylist: playlist.snapshot)
                guard item.catalogDeduplicationKey.map({ !syncedPlaylistKeys.contains($0) }) ?? true
                else { continue }
                append(
                    item,
                    to: &candidates,
                    seenIDs: &seenIDs,
                    seenCatalogKeys: &seenCatalogKeys
                )
            }
            candidatesBySource[source] = candidates
        }

        var result: [HomeFeaturedRecommendation] = []
        var seenIDs = Set<String>()
        var seenCatalogKeys = Set<String>()
        let maximumSourceItemCount = candidatesBySource.values.map(\.count).max() ?? 0
        for offset in 0..<maximumSourceItemCount {
            for source in sources where result.count < featuredLimit {
                guard let candidates = candidatesBySource[source], candidates.indices.contains(offset)
                else { continue }
                append(
                    candidates[offset],
                    to: &result,
                    seenIDs: &seenIDs,
                    seenCatalogKeys: &seenCatalogKeys
                )
            }
        }

        let localItems = includeLibraryFallback ? localFeaturedRecommendations(
            playlists: playlists,
            recentTracks: recentTracks,
            albums: albums,
            tracks: tracks
        ).map { HomeFeaturedRecommendation(item: $0) } : []
        for item in localItems where result.count < featuredLimit {
            if let key = item.catalogDeduplicationKey, queuedTrackKeys.contains(key) {
                continue
            }
            append(
                item,
                to: &result,
                seenIDs: &seenIDs,
                seenCatalogKeys: &seenCatalogKeys
            )
        }
        return result
    }

    private static func localFeaturedRecommendations(
        playlists: [LibraryPlaylistValue],
        recentTracks: [Track],
        albums: [Album],
        tracks: [Track]
    ) -> [HomeDiscoveryItem] {
        let eligiblePlaylists = playlists.filter { playlist in
            isDiscoverable(playlist)
        }
        var result: [HomeDiscoveryItem] = []
        var seen = Set<String>()

        for source in visibleSources {
            let sourcePlaylists = eligiblePlaylists
                .filter { $0.source == source }
                .sorted { lhs, rhs in playlistCreationOrder(lhs, rhs) }
            let preferredPlaylist = sourcePlaylists.first(where: {
                $0.ownership == .account
            }) ?? sourcePlaylists.first(where: { $0.isFeatured })

            if let preferredPlaylist {
                append(HomeDiscoveryItem(playlist: preferredPlaylist), to: &result, seen: &seen)
            } else if let recentTrack = recentTracks.first(where: { $0.source == source }) {
                append(HomeDiscoveryItem(track: recentTrack), to: &result, seen: &seen)
            } else if let album = albums.first(where: { $0.source == source }) {
                append(HomeDiscoveryItem(album: album), to: &result, seen: &seen)
            } else if let track = tracks.first(where: { $0.source == source }) {
                append(HomeDiscoveryItem(track: track), to: &result, seen: &seen)
            }
        }

        let accountPlaylists = eligiblePlaylists
            .filter { $0.ownership == .account }
            .sorted { lhs, rhs in playlistCreationOrder(lhs, rhs) }
        let featuredPlaylists = eligiblePlaylists
            .filter { $0.isFeatured }
            .sorted { lhs, rhs in playlistCreationOrder(lhs, rhs) }
        let localAlbums = albums.filter { $0.source == .mock }
        let localTracks = tracks.filter { $0.source == .mock }

        let fillItems = accountPlaylists.map { HomeDiscoveryItem(playlist: $0) }
            + featuredPlaylists.map { HomeDiscoveryItem(playlist: $0) }
            + recentTracks.map { HomeDiscoveryItem(track: $0) }
            + localAlbums.map { HomeDiscoveryItem(album: $0) }
            + localTracks.map { HomeDiscoveryItem(track: $0) }

        for item in fillItems where result.count < featuredLimit {
            append(item, to: &result, seen: &seen)
        }
        return result
    }

    private static func uniqueRecommendationTracks(_ tracks: [Track]) -> [Track] {
        var result: [Track] = []
        var seen = Set<String>()
        for track in tracks {
            let key = HomeFeaturedRecommendation.trackDeduplicationKey(track)
                ?? track.sourceIdentity
            guard seen.insert(key).inserted else { continue }
            result.append(track)
        }
        return result
    }

    private static func append(
        _ item: HomeFeaturedRecommendation,
        to items: inout [HomeFeaturedRecommendation],
        seenIDs: inout Set<String>,
        seenCatalogKeys: inout Set<String>
    ) {
        guard seenIDs.insert(item.id).inserted else { return }
        if let key = item.catalogDeduplicationKey,
           !seenCatalogKeys.insert(key).inserted {
            return
        }
        items.append(item)
    }

    static func musicServiceCollections(
        playlists: [LibraryPlaylistValue],
        recentTracks: [Track],
        albums: [Album],
        tracks: [Track]
    ) -> [HomeMusicServiceCollection] {
        CatalogSource.remoteSources.compactMap { source in
            let sourcePlaylists = playlists
                .filter {
                    $0.source == source
                        && $0.ownership == .account
                        && isDiscoverable($0)
                }
                .sorted { lhs, rhs in playlistCreationOrder(lhs, rhs) }
                .map { HomeDiscoveryItem(playlist: $0) }
            let sourceAlbums = albums
                .filter { $0.source == source }
                .map { HomeDiscoveryItem(album: $0) }
            let recentSourceTracks = recentTracks
                .filter { $0.source == source }
                .map { HomeDiscoveryItem(track: $0) }
            let importedSourceTracks = tracks
                .filter { $0.source == source }
                .map { HomeDiscoveryItem(track: $0) }

            var items: [HomeDiscoveryItem] = []
            var seen = Set<String>()
            let candidates = sourcePlaylists
                + recentSourceTracks
                + sourceAlbums
                + importedSourceTracks
            for item in candidates where items.count < sourceSectionLimit {
                append(item, to: &items, seen: &seen)
            }
            guard !items.isEmpty else { return nil }
            return HomeMusicServiceCollection(source: source, items: items)
        }
    }

    private static func isDiscoverable(_ playlist: LibraryPlaylistValue) -> Bool {
        !playlist.isSystemCollection && playlist.kind != .radio
    }

    static func playlistCreationOrder(_ lhs: LibraryPlaylistValue, _ rhs: LibraryPlaylistValue) -> Bool {
        // Opening or playing an account playlist can sync it; that must not move its card.
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.localID.uuidString < rhs.localID.uuidString
    }

    private static func append(
        _ item: HomeDiscoveryItem,
        to items: inout [HomeDiscoveryItem],
        seen: inout Set<String>
    ) {
        guard seen.insert(item.id).inserted else { return }
        items.append(item)
    }
}

nonisolated struct HomeSourceDiagnostic: Hashable, Sendable {
    let source: CatalogSource
    let playlistCount: Int
    let trackCount: Int
    let albumCount: Int
    let playlistArtworkPercent: Int
    let trackArtworkPercent: Int
    let albumArtworkPercent: Int
    let titleSamples: [String]

    var fingerprint: String {
        [
            source.rawValue,
            String(playlistCount),
            String(trackCount),
            String(albumCount),
            String(playlistArtworkPercent),
            String(trackArtworkPercent),
            String(albumArtworkPercent),
            titleSamples.joined(separator: ","),
        ].joined(separator: ":")
    }

    @MainActor
    static func make(
        playlists: [LibraryPlaylistValue],
        tracks: [Track],
        albums: [Album]
    ) -> [HomeSourceDiagnostic] {
        [CatalogSource.mock, .netease, .qq, .joox].map { source in
            let sourcePlaylists = playlists.filter { $0.source == source }
            let sourceTracks = tracks.filter { $0.source == source }
            let sourceAlbums = albums.filter { $0.source == source }
            let samples = (
                sourcePlaylists.prefix(1).map(\.name)
                    + sourceAlbums.prefix(1).map(\.name)
                    + sourceTracks.prefix(1).map(\.name)
            ).map(safeTitleSample)
            return HomeSourceDiagnostic(
                source: source,
                playlistCount: sourcePlaylists.count,
                trackCount: sourceTracks.count,
                albumCount: sourceAlbums.count,
                playlistArtworkPercent: percentage(
                    populated: sourcePlaylists.lazy.filter { $0.pictureID?.isEmpty == false }.count,
                    total: sourcePlaylists.count
                ),
                trackArtworkPercent: percentage(
                    populated: sourceTracks.lazy.filter { $0.coverURL?.isEmpty == false }.count,
                    total: sourceTracks.count
                ),
                albumArtworkPercent: percentage(
                    populated: sourceAlbums.lazy.filter { $0.pictureID?.isEmpty == false }.count,
                    total: sourceAlbums.count
                ),
                titleSamples: samples
            )
        }
    }

    private static func percentage(populated: Int, total: Int) -> Int {
        guard total > 0 else { return 0 }
        return populated * 100 / total
    }

    private static func safeTitleSample(_ value: String) -> String {
        let singleLine = value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return String(singleLine.prefix(24))
    }
}

extension CatalogResponseDiagnostics {
    static func homeLibrarySnapshot(_ summaries: [HomeSourceDiagnostic]) {
#if DEBUG
        let logger = Logger(
            subsystem: Bundle.main.bundleIdentifier ?? "elk",
            category: "CatalogResponse"
        )
        for summary in summaries {
            let samples = summary.titleSamples.joined(separator: " / ")
            logger.debug(
                "home source=\(summary.source.rawValue, privacy: .public) playlists=\(summary.playlistCount, privacy: .public) tracks=\(summary.trackCount, privacy: .public) albums=\(summary.albumCount, privacy: .public) playlist_artwork_pct=\(summary.playlistArtworkPercent, privacy: .public) track_artwork_pct=\(summary.trackArtworkPercent, privacy: .public) album_artwork_pct=\(summary.albumArtworkPercent, privacy: .public) title_samples=\(samples, privacy: .public)"
            )
        }
#endif
    }
}
