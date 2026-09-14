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

nonisolated struct MusicArtistSnapshot: Identifiable, Hashable, Codable, Sendable {
    let id: CatalogEntityID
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
}

nonisolated struct MusicAlbumSnapshot: Identifiable, Hashable, Codable, Sendable {
    let id: CatalogEntityID
    let title: String
    let artists: [MusicArtistSnapshot]
    let artworkURL: String?

    init(
        source: CatalogSource,
        providerID: String,
        title: String,
        artists: [MusicArtistSnapshot] = [],
        artworkURL: String? = nil
    ) {
        id = CatalogEntityID(source: source, kind: .album, providerID: providerID)
        self.title = title
        self.artists = artists
        self.artworkURL = artworkURL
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
    let artistSnapshots: [MusicArtistSnapshot]
    let albumSnapshot: MusicAlbumSnapshot?

    var id: String { "\(source.rawValue):track:\(playbackID)" }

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

    func search(
        _ query: String,
        sources: [CatalogSource],
        page: Int = 1,
        limit: Int = 12
    ) async -> [SourceSearchResult] {
        let requestedPage = max(page, 1)
        let requestedLimit = max(limit, 1)
        let requestedSources = registry.catalogSources.filter(sources.contains)
        return await withTaskGroup(of: SourceSearchResult.self) { group in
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
                results.append(result)
            }
            return results.sorted { lhs, rhs in
                sourceOrder(lhs.source) < sourceOrder(rhs.source)
            }
        }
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
        return try await service.albumTracks(
            id: albumID.providerID,
            page: max(page, 1),
            limit: max(limit, 1)
        )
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
        guard artistID.kind == .artist,
              let service = registry.catalogDetailService(for: artistID.source)
        else {
            throw MusicServiceError.sourceUnavailable
        }
        return try await service.artistContent(
            id: artistID.providerID,
            page: max(page, 1),
            limit: max(limit, 1)
        )
    }

    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL {
        guard let service = registry.officialPlaybackService(for: request.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        return try await service.streamURL(for: request)
    }

    func lyrics(for request: CatalogLyricsRequest) async throws -> SourceLyrics {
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
        case .joox:
            break
        case .mock, .spotify:
            // Local embedded lyrics are owned by PlayerController. This
            // catalog layer must not reinterpret or refetch them.
            throw MusicServiceError.sourceUnavailable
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
