import Foundation

nonisolated enum CatalogEntityKind: String, Codable, Hashable, Sendable {
    case artist
    case album
    case track
    case playlist
}

/// A provider-scoped identity. Provider identifiers must not be compared
/// across sources, even when two services describe the same recording.
nonisolated struct CatalogEntityID: Codable, Hashable, Sendable {
    let source: CatalogSource
    let kind: CatalogEntityKind
    let providerID: String
}

/// Only endpoint fields are duplicated across services; display metadata lives
/// once on the recording snapshot. Old cached snapshots decode without mappings.
nonisolated struct CatalogTrackReference: Codable, Hashable, Sendable {
    let id: CatalogEntityID
    let playbackID: String
    let providerType: Int?
    let lyricID: String?
    let duration: TimeInterval
    var searchID: String { "\(id.source.rawValue):track:\(playbackID)" }
}

nonisolated struct MusicArtistSnapshot: Identifiable, Hashable, Codable, Sendable {
    let id: CatalogEntityID
    var alternateIDs: [CatalogEntityID]?
    var providerIDs: [CatalogEntityID] { Array(Set([id] + (alternateIDs ?? []))).sorted { String(describing: $0) < String(describing: $1) } }
    let name: String
    let artworkURL: String?

    init(
        source: CatalogSource,
        providerID: String,
        name: String,
        artworkURL: String? = nil
    ) {
        id = CatalogEntityID(source: source, kind: .artist, providerID: providerID)
        self.name = name
        self.artworkURL = artworkURL
    }

    var source: CatalogSource { id.source }
    var providerID: String { id.providerID }
    var displayName: String { MusicDisplayText.simplified(name) }

    var hasProviderIdentity: Bool {
        Self.isProviderIdentity(id)
    }

    static func isProviderIdentity(_ id: CatalogEntityID) -> Bool {
        id.kind == .artist && !id.providerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !id.providerID.hasPrefix("display:")
            && !id.providerID.hasPrefix("search-track:")
    }

    /// Name matching is only a fallback when an endpoint is missing. Equal
    /// names must never override two different real provider identities.
    func matches(_ other: MusicArtistSnapshot) -> Bool {
        let ownIDs = providerIDs.filter(Self.isProviderIdentity)
        let otherIDs = other.providerIDs.filter(Self.isProviderIdentity)
        if !ownIDs.isEmpty && !otherIDs.isEmpty {
            return !Set(ownIDs).isDisjoint(with: otherIDs)
        }
        let key = MusicDisplayText.normalized(name)
        return source == other.source && !key.isEmpty && key == MusicDisplayText.normalized(other.name)
    }
}

nonisolated struct MusicAlbumSnapshot: Identifiable, Hashable, Codable, Sendable {
    let id: CatalogEntityID
    var alternateIDs: [CatalogEntityID]?
    var providerIDs: [CatalogEntityID] { Array(Set([id] + (alternateIDs ?? []))).sorted { String(describing: $0) < String(describing: $1) } }
    let title: String
    let artists: [MusicArtistSnapshot]
    let artworkURL: String?
    let releaseDate: Date?

    init(
        source: CatalogSource,
        providerID: String,
        title: String,
        artists: [MusicArtistSnapshot] = [],
        artworkURL: String? = nil,
        releaseDate: Date? = nil
    ) {
        id = CatalogEntityID(source: source, kind: .album, providerID: providerID)
        self.title = title
        self.artists = artists
        self.artworkURL = artworkURL
        self.releaseDate = releaseDate
    }

    var source: CatalogSource { id.source }
    var providerID: String { id.providerID }
    var artistNames: [String] { artists.map(\.name) }
}

nonisolated struct MusicTrackSnapshot: Identifiable, Hashable, Codable, Sendable {
    let source: CatalogSource
    let catalogID: String
    let playbackID: String
    /// Provider-specific media type used by protocols such as QQ Music's
    /// vkey and playlist mutation APIs.
    let providerType: Int?
    let title: String
    let artists: [String]
    let album: String
    let pictureID: String?
    let lyricID: String?
    let duration: TimeInterval
    var artistSnapshots: [MusicArtistSnapshot]
    let albumSnapshot: MusicAlbumSnapshot?

    var alternateProviders: [CatalogTrackReference]?
    /// A durable entity can survive without a currently associated provider.
    var hasPrimaryProvider: Bool?
    var providerReferences: [CatalogTrackReference] {
        let own = CatalogTrackReference(id: entityID, playbackID: playbackID, providerType: providerType, lyricID: lyricID, duration: duration)
        var seen = Set<String>()
        return ((hasPrimaryProvider == false ? [] : [own]) + (alternateProviders ?? []))
            .filter { seen.insert($0.searchID).inserted }
    }

    var id: String { "\(source.rawValue):track:\(playbackID)" }

    var displayDuration: TimeInterval {
        if duration.isFinite && duration > 0 { return duration }
        return providerReferences.first { $0.duration.isFinite && $0.duration > 0 }?.duration ?? 0
    }

    var entityID: CatalogEntityID {
        CatalogEntityID(source: source, kind: .track, providerID: catalogID)
    }

    init(
        source: CatalogSource,
        catalogID: String,
        playbackID: String,
        providerType: Int? = nil,
        title: String,
        artists: [String],
        album: String,
        pictureID: String?,
        lyricID: String?,
        duration: TimeInterval,
        artistSnapshots: [MusicArtistSnapshot]? = nil,
        albumSnapshot: MusicAlbumSnapshot? = nil
    ) {
        self.source = source
        self.catalogID = catalogID
        self.playbackID = playbackID
        self.providerType = providerType
        self.title = title
        self.artists = artists
        self.album = album
        self.pictureID = pictureID
        self.lyricID = lyricID
        self.duration = duration

        let resolvedArtists = artistSnapshots ?? artists.map {
            MusicArtistSnapshot(
                source: source,
                providerID: Self.displayFallbackID(for: $0),
                name: $0
            )
        }
        self.artistSnapshots = resolvedArtists
        if let albumSnapshot {
            self.albumSnapshot = albumSnapshot
        } else if album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.albumSnapshot = nil
        } else {
            // Display-only fallback identities deliberately remain scoped to
            // one source. They are not evidence that records should be merged
            // in the persistent library.
            let artistKey = resolvedArtists.map(\.providerID).joined(separator: ":")
            self.albumSnapshot = MusicAlbumSnapshot(
                source: source,
                providerID: "\(Self.displayFallbackID(for: album)):\(artistKey)",
                title: album,
                artists: resolvedArtists,
                artworkURL: pictureID
            )
        }
    }

    var artistName: String {
        artists.isEmpty ? "未知艺人" : artists.joined(separator: " / ")
    }

    var directArtworkURL: String? {
        guard let pictureID,
              pictureID.hasPrefix("https://") || pictureID.hasPrefix("http://")
        else { return nil }
        return pictureID
    }

    /// A persistable artwork locator understood by `ArtworkView`.
    ///
    /// Catalogs that already return an image URL keep using it directly. Joox
    /// search results only contain a `pic_id`, so retain that identifier in a
    /// pyncmd reference rather than treating it as a URL and losing the cover
    /// once the result is imported into the local library.
    var artworkReference: String? {
        if let directArtworkURL {
            return directArtworkURL
        }
        guard source == .joox,
              let pictureID = pictureID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pictureID.isEmpty
        else {
            return nil
        }
        return PyncmdArtworkRequest(
            source: .joox,
            id: pictureID,
            size: 800
        )?.reference
    }

    private static func displayFallbackID(for value: String) -> String {
        let normalized = value
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return "display:\(normalized)"
    }
}

nonisolated struct SourceSearchResult: Identifiable, Equatable, Sendable {
    let source: CatalogSource
    let page: Int
    let hasMore: Bool
    let artistHasMore: Bool
    let albumHasMore: Bool
    let tracks: [MusicTrackSnapshot]
    let artists: [MusicArtistSnapshot]
    let albums: [MusicAlbumSnapshot]
    let errorMessage: String?

    var id: CatalogSource { source }

    init(
        source: CatalogSource,
        page: Int = 1,
        hasMore: Bool = false,
        artistHasMore: Bool? = nil,
        albumHasMore: Bool? = nil,
        tracks: [MusicTrackSnapshot],
        artists: [MusicArtistSnapshot]? = nil,
        albums: [MusicAlbumSnapshot]? = nil,
        errorMessage: String?
    ) {
        self.source = source
        self.page = page
        self.hasMore = hasMore
        self.artistHasMore = artistHasMore ?? hasMore
        self.albumHasMore = albumHasMore ?? hasMore
        self.tracks = tracks
        self.artists = artists ?? Self.uniqued(tracks.flatMap(\.artistSnapshots))
        self.albums = albums ?? Self.uniqued(tracks.compactMap(\.albumSnapshot))
        self.errorMessage = errorMessage
    }

    private static func uniqued<Entity: Identifiable>(_ values: [Entity]) -> [Entity]
    where Entity.ID: Hashable {
        var seen: Set<Entity.ID> = []
        return values.filter { seen.insert($0.id).inserted }
    }
}

nonisolated struct MusicCatalogService: Sendable {
    let registry: MusicSourceRegistry

    var availableSources: Set<CatalogSource> {
        Set(registry.catalogSources)
    }

    var registeredSources: Set<CatalogSource> { Set(registry.registeredSources) }

    func search(
        _ query: String,
        sources: [CatalogSource],
        page: Int = 1,
        limit: Int = 12
    ) async -> [SourceSearchResult] {
        let graphGeneration = ArtistCollaborationStore.shared.recordingGeneration()
        let requestedPage = max(page, 1)
        let requestedLimit = max(limit, 1)
        let requestedSources = registry.catalogSources.filter(sources.contains)
        let results = await withTaskGroup(of: SourceSearchResult.self) { group in
            for source in requestedSources {
                guard let service = registry.catalogService(for: source) else { continue }
                let sourceLimit = min(requestedLimit, source == .joox ? 100 : 50)
                group.addTask {
                    do {
                        if let categorizedService = service
                            as? any MusicCategorizedSearchSourceService {
                            let categorized = try await categorizedService.categorizedSearch(
                                query,
                                page: requestedPage,
                                limit: sourceLimit
                            )
                            return SourceSearchResult(
                                source: source,
                                page: requestedPage,
                                hasMore: categorized.trackHasMore
                                    ?? (categorized.tracks.count >= sourceLimit),
                                artistHasMore: categorized.artistHasMore
                                    ?? ((categorized.artists?.count ?? 0) >= sourceLimit),
                                albumHasMore: categorized.albumHasMore
                                    ?? ((categorized.albums?.count ?? 0) >= sourceLimit),
                                tracks: categorized.tracks,
                                artists: requestedPage == 1
                                    ? categorized.artists
                                    : categorized.artists ?? [],
                                albums: requestedPage == 1
                                    ? categorized.albums
                                    : categorized.albums ?? [],
                                errorMessage: nil
                            )
                        }
                        let tracks = try await service.search(
                            query,
                            page: requestedPage,
                            limit: sourceLimit
                        )
                        return SourceSearchResult(
                            source: source,
                            page: requestedPage,
                            hasMore: tracks.count >= sourceLimit,
                            tracks: tracks,
                            errorMessage: nil
                        )
                    } catch is CancellationError {
                        return SourceSearchResult(
                            source: source,
                            page: requestedPage,
                            hasMore: false,
                            tracks: [],
                            errorMessage: nil
                        )
                    } catch {
                        CatalogResponseDiagnostics.searchFailed(source: source, page: requestedPage, error: error)
                        return SourceSearchResult(
                            source: source,
                            page: requestedPage,
                            hasMore: false,
                            tracks: [],
                            errorMessage: error.localizedDescription
                        )
                    }
                }
            }

            var results: [SourceSearchResult] = []
            for await result in group {
                if registry.catalogService(for: result.source) != nil { results.append(result) }
            }
            return results.sorted { lhs, rhs in
                sourceOrder(lhs.source) < sourceOrder(rhs.source)
            }
        }
        ArtistCollaborationStore.shared.recordInBackground(results.flatMap(\.tracks), ifGeneration: graphGeneration)
        return results
    }

    func searchSuggestions(
        _ query: String,
        source: CatalogSource,
        limit: Int = 8
    ) async throws -> [MusicSearchSuggestion] {
        try Task.checkCancellation()
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty,
              let service = registry.searchSuggestionService(for: source)
        else {
            return []
        }
        return try await service.searchSuggestions(
            keyword,
            limit: min(max(limit, 1), 12)
        )
    }

    func albumTracks(
        for album: MusicAlbumSnapshot,
        page: Int = 1,
        limit: Int = 50
    ) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        try await albumTracks(for: album.id, page: page, limit: limit)
    }

    func albumTracks(
        for albumID: CatalogEntityID,
        page: Int = 1,
        limit: Int = 50
    ) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        try Task.checkCancellation()
        guard albumID.kind == .album,
              let service = registry.catalogDetailService(for: albumID.source)
        else {
            throw MusicServiceError.sourceUnavailable
        }
        let contextProvider = service as? any CatalogSnapshotContextProviding
        let contextID = await contextProvider?.catalogSnapshotContextID() ?? "public"
        let cacheKey = CatalogResponseCache.key(["album", albumID.source.rawValue, albumID.providerID, contextID, String(page), String(limit)])
        let lookup = await CatalogResponseCache.shared.lookup(for: cacheKey, as: MusicCatalogPage<MusicTrackSnapshot>.self)
        if let cached = lookup.value {
            try Task.checkCancellation()
            guard (await contextProvider?.catalogSnapshotContextID() ?? "public") == contextID else { throw CancellationError() }
            return cached
        }
        let graphGeneration = ArtistCollaborationStore.shared.recordingGeneration()
        let result = try await service.albumTracks(
            id: albumID.providerID,
            page: max(page, 1),
            limit: max(limit, 1)
        )
        guard result.items.allSatisfy({ $0.source == albumID.source }) else {
            throw MusicServiceError.invalidResponse
        }
        try Task.checkCancellation()
        guard (await contextProvider?.catalogSnapshotContextID() ?? "public") == contextID else { throw CancellationError() }
        if await CatalogResponseCache.shared.insert(result, for: cacheKey, ifGeneration: lookup.generation) {
            ArtistCollaborationStore.shared.recordInBackground(result.items, ifGeneration: graphGeneration)
        }
        return result
    }

    func artistContent(
        for artist: MusicArtistSnapshot,
        page: Int = 1,
        limit: Int = 20
    ) async throws -> MusicArtistContent {
        try await artistContent(for: artist.id, page: page, limit: limit)
    }

    func artistContent(
        for artistID: CatalogEntityID,
        page: Int = 1,
        limit: Int = 20
    ) async throws -> MusicArtistContent {
        try Task.checkCancellation()
        guard MusicArtistSnapshot.isProviderIdentity(artistID),
              let service = registry.catalogDetailService(for: artistID.source)
        else {
            throw MusicServiceError.sourceUnavailable
        }
        let contextProvider = service as? any CatalogSnapshotContextProviding
        let contextID = await contextProvider?.catalogSnapshotContextID() ?? "public"
        let cacheKey = CatalogResponseCache.key(["artist", artistID.source.rawValue, artistID.providerID, contextID, String(page), String(limit)])
        let lookup = await CatalogResponseCache.shared.lookup(for: cacheKey, as: MusicArtistContent.self)
        if let cached = lookup.value {
            try Task.checkCancellation()
            guard (await contextProvider?.catalogSnapshotContextID() ?? "public") == contextID else { throw CancellationError() }
            return cached
        }
        let graphGeneration = ArtistCollaborationStore.shared.recordingGeneration()
        let result = try await service.artistContent(
            id: artistID.providerID,
            page: max(page, 1),
            limit: max(limit, 1)
        )
        try Task.checkCancellation()
        guard (await contextProvider?.catalogSnapshotContextID() ?? "public") == contextID else { throw CancellationError() }
        if await CatalogResponseCache.shared.insert(result, for: cacheKey, ifGeneration: lookup.generation) {
            ArtistCollaborationStore.shared.recordInBackground(result.tracks.items, ifGeneration: graphGeneration)
        }
        return result
    }

    func artistTrackSources(for artist: MusicArtistSnapshot) -> [CatalogEntityID] {
        artist.providerIDs.filter {
            MusicArtistSnapshot.isProviderIdentity($0) && registry.catalogDetailService(for: $0.source) != nil
        }.sorted {
            let left = CatalogSourcePriority.weight($0.source)
            let right = CatalogSourcePriority.weight($1.source)
            if left != right { return left > right }
            if $0 == artist.id { return $1 != artist.id }
            if $1 == artist.id { return false }
            return UnifiedCatalogIdentity.key($0) < UnifiedCatalogIdentity.key($1)
        }
    }

    func artistHeroArtwork(for artist: MusicArtistSnapshot, recordings: [MusicTrackSnapshot]) async -> String? {
        let knownArtist = await ArtistCollaborationStore.shared.identity(for: artist) ?? artist
        guard registry.catalogService(for: .qq) != nil,
              ArtistHeroArtworkPolicy.qqArtworkURL(for: knownArtist) != nil else { return nil }
        return await ArtistHeroArtworkResolver.shared.artwork(for: knownArtist, recordings: recordings) { query in
            guard let service = registry.catalogService(for: .qq) else { return [] }
            return try await service.search(query, page: 1, limit: 50)
        } validate: { url in
            _ = try await RemoteArtworkCache.shared.data(for: url)
        }
    }

    /// Full credited song pages, separate from the provider's short hot-song
    /// preview and album list. Used to incrementally learn collaboration edges.
    func artistTracks(for artistID: CatalogEntityID, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        try Task.checkCancellation()
        guard MusicArtistSnapshot.isProviderIdentity(artistID),
              let service = registry.catalogDetailService(for: artistID.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        let result = try await service.artistTracks(id: artistID.providerID, page: max(page, 1), limit: min(max(limit, 1), 50))
        guard result.items.allSatisfy({ $0.source == artistID.source }) else { throw MusicServiceError.invalidResponse }
        // The collaboration loader records each page with its cancellation
        // generation, preventing stale pages from being inserted after leaving.
        return result
    }

    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL {
        guard let service = registry.officialPlaybackService(for: request.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        return try await service.streamURL(for: request)
    }

    /// Playback needs recording candidates only, not artist/album search pages.
    /// The caller validates identity before trying any returned endpoint.
    func playbackCandidates(for recording: MusicTrackSnapshot, source: CatalogSource) async -> [MusicTrackSnapshot] {
        let query = ([recording.title] + recording.artists.prefix(2)).joined(separator: " ")
        guard registry.supportsOfficialPlayback(for: source),
              let service = registry.catalogService(for: source) else { return [] }
        do {
            try Task.checkCancellation()
            let candidates = try await service.search(query, page: 1, limit: 12)
            try Task.checkCancellation()
            return candidates.filter { $0.source == source }
        } catch { return [] }
    }

    func lyrics(for request: CatalogLyricsRequest) async throws -> SourceLyrics {
        guard registry.catalogService(for: request.source) != nil else { throw MusicServiceError.sourceUnavailable }
        // The playback lyrics cache owns persistence and explicit refresh.
        // A second response-cache layer here would hide that invalidation.
        return try await loadLyrics(for: request)
    }

    private func loadLyrics(for request: CatalogLyricsRequest) async throws -> SourceLyrics {
        try Task.checkCancellation()

        switch request.source {
        case .netease, .qq:
            if let officialService = registry.officialLyricsService(for: request.source) {
                do {
                    let official = try await officialService.lyrics(for: request)
                    try Task.checkCancellation()
                    if let normalized = normalizedLyrics(official) {
                        return normalized
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Official failures deliberately continue through the
                    // same UnblockService fallback used by Joox.
                    try Task.checkCancellation()
                }
            }
        case .joox, .appleMusic:
            break
        default:
            if let service = registry.officialLyricsService(for: request.source) {
                return try await service.lyrics(for: request)
            }
            throw MusicServiceError.sourceUnavailable
        }

        guard await UnlockChannelStore.shared.canAttempt(.pyncmd) else {
            throw MusicServiceError.lyricsUnavailable
        }
        guard let fallback = try await UnblockService.resolveLyrics(
            UnblockLyricsQuery(request)
        ) else {
            throw MusicServiceError.lyricsUnavailable
        }
        return SourceLyrics(
            original: fallback.original,
            translated: fallback.translated,
            provenance: .pyncmd
        )
    }

    private func normalizedLyrics(_ lyrics: SourceLyrics) -> SourceLyrics? {
        let original = lyrics.original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return nil }
        let trimmedTranslation = lyrics.translated?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return SourceLyrics(
            original: original,
            translated: trimmedTranslation.flatMap { $0.isEmpty ? nil : $0 },
            provenance: lyrics.provenance
        )
    }

    private func sourceOrder(_ source: CatalogSource) -> Int {
        registry.catalogSources.firstIndex(of: source) ?? .max
    }
}
