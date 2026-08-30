import Foundation

nonisolated struct MusicTrackSnapshot: Identifiable, Hashable, Sendable {
    let source: CatalogSource
    let catalogID: String
    let playbackID: String
    let title: String
    let artists: [String]
    let album: String
    let pictureID: String?
    let lyricID: String?
    let duration: TimeInterval

    var id: String { "\(source.rawValue):track:\(playbackID)" }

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
}

nonisolated struct SourceSearchResult: Identifiable, Equatable, Sendable {
    let source: CatalogSource
    let tracks: [MusicTrackSnapshot]
    let errorMessage: String?

    var id: CatalogSource { source }
}

nonisolated struct MusicCatalogService: Sendable {
    let registry: MusicSourceRegistry

    var availableSources: Set<CatalogSource> {
        Set(registry.catalogSources)
    }

    func search(
        _ query: String,
        sources: [CatalogSource],
        limit: Int = 12
    ) async -> [SourceSearchResult] {
        let requestedSources = registry.catalogSources.filter(sources.contains)
        return await withTaskGroup(of: SourceSearchResult.self) { group in
            for source in requestedSources {
                guard let service = registry.catalogService(for: source) else { continue }
                group.addTask {
                    do {
                        let tracks = try await service.search(query, limit: limit)
                        return SourceSearchResult(
                            source: source,
                            tracks: tracks,
                            errorMessage: nil
                        )
                    } catch is CancellationError {
                        return SourceSearchResult(
                            source: source,
                            tracks: [],
                            errorMessage: nil
                        )
                    } catch {
                        return SourceSearchResult(
                            source: source,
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
