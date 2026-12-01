import Foundation

/// Catalog-only Joox integration. It intentionally has no account, Keychain,
/// login, or official playback capability.
actor JooxMusicService: MusicCatalogDetailService, MusicCategorizedSearchSourceService,
    MusicSearchSuggestionSourceService
{
    static let shared = JooxMusicService()

    nonisolated let source: CatalogSource = .joox
    private let catalogClient: JooxCatalogClient
    private let pyncmdClient: PyncmdClient

    init(
        catalogClient: JooxCatalogClient = .shared,
        pyncmdClient: PyncmdClient = .shared
    ) {
        self.catalogClient = catalogClient
        self.pyncmdClient = pyncmdClient
    }

    func search(
        _ query: String,
        page: Int,
        limit: Int
    ) async throws -> [MusicTrackSnapshot] {
        let requestedPage = max(page, 1)
        let requestedLimit = max(limit, 1)
        let response = try await catalogClient.search(query)
        let offset = try pageOffset(page: requestedPage, pageSize: requestedLimit)
        let items = response.tracks.dropFirst(offset).prefix(requestedLimit)
        let tracks = items.map(mapTrack)
        CatalogResponseDiagnostics.mappedSearch(
            source: .joox,
            page: requestedPage,
            tracks: tracks
        )
        return tracks
    }

    func searchSuggestions(
        _ query: String,
        limit: Int
    ) async throws -> [MusicSearchSuggestion] {
        try Task.checkCancellation()
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return [] }
        let hints = try await catalogClient.searchSuggestions(keyword)
        let suggestions = hints.compactMap { hint -> MusicSearchSuggestion? in
            if let singer = hint.singer {
                let name = singer.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return nil }
                return MusicSearchSuggestion(
                    source: .joox,
                    providerID: singer.id,
                    query: name,
                    detail: nil,
                    kind: .artist,
                    artworkReference: singer.artworkURL,
                    artworkSeed: singer.id
                )
            }
            if let prompt = hint.prompt {
                let name = prompt.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return nil }
                return MusicSearchSuggestion(
                    source: .joox,
                    providerID: prompt.id,
                    query: name,
                    detail: nil,
                    kind: .keyword,
                    artworkReference: nil,
                    artworkSeed: nil
                )
            }
            return nil
        }
        return MusicSearchSuggestion.limited(suggestions, to: limit)
    }

    func categorizedSearch(
        _ query: String,
        page: Int,
        limit: Int
    ) async throws -> MusicCategorizedSearchResults {
        let requestedPage = max(page, 1)
        let requestedLimit = max(limit, 1)
        let offset = try pageOffset(page: requestedPage, pageSize: requestedLimit)

        async let trackPage = catalogClient.search(query)
        async let albumPage = searchAlbumsIfAvailable(query)
        async let artistPage = searchArtistsIfAvailable(query)
        let (trackResponse, albumResponse, artistResponse) = try await (
            trackPage,
            albumPage,
            artistPage
        )
        let tracks = trackResponse.tracks
            .dropFirst(offset)
            .prefix(requestedLimit)
            .map(mapTrack)
        let artists = artistResponse.map {
            $0.artists
                .dropFirst(offset)
                .prefix(requestedLimit)
                .map(mapArtist)
        }
        let albums = albumResponse.map {
            $0.albums
                .dropFirst(offset)
                .prefix(requestedLimit)
                .map(mapAlbum)
        }
        CatalogResponseDiagnostics.mappedSearch(
            source: .joox,
            page: requestedPage,
            tracks: tracks
        )
        return MusicCategorizedSearchResults(
            tracks: tracks,
            artists: artists,
            albums: albums,
            trackHasMore: tracks.count >= requestedLimit,
            artistHasMore: artists.map { $0.count >= requestedLimit },
            albumHasMore: albums.map { $0.count >= requestedLimit }
        )
    }

    func albumTracks(
        id: String,
        page: Int,
        limit: Int
    ) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        let requestedPage = max(page, 1)
        let requestedLimit = min(max(limit, 1), 50)
        let response = try await catalogClient.albumTracks(
            id: id,
            index: try pageOffset(page: requestedPage, pageSize: requestedLimit),
            limit: requestedLimit
        )
        return MusicCatalogPage(
            items: response.tracks.map(mapTrack),
            page: requestedPage,
            pageSize: requestedLimit,
            totalCount: response.totalCount,
            hasMore: hasMore(nextIndex: response.nextIndex, totalCount: response.totalCount)
        )
    }

    func artistContent(
        id: String,
        page: Int,
        limit: Int
    ) async throws -> MusicArtistContent {
        let requestedPage = max(page, 1)
        let requestedLimit = min(max(limit, 1), 50)
        let index = try pageOffset(page: requestedPage, pageSize: requestedLimit)
        async let tracksResponse = catalogClient.artistTracks(
            id: id,
            index: index,
            limit: requestedLimit
        )
        async let albumsResponse = catalogClient.artistAlbums(
            id: id,
            index: index,
            limit: requestedLimit
        )
        let (trackPage, albumPage) = try await (tracksResponse, albumsResponse)
        return MusicArtistContent(
            tracks: MusicCatalogPage(
                items: trackPage.tracks.map(mapTrack),
                page: requestedPage,
                pageSize: requestedLimit,
                totalCount: trackPage.totalCount,
                hasMore: hasMore(
                    nextIndex: trackPage.nextIndex,
                    totalCount: trackPage.totalCount
                )
            ),
            albums: MusicCatalogPage(
                items: albumPage.albums.map(mapAlbum),
                page: requestedPage,
                pageSize: requestedLimit,
                totalCount: albumPage.totalCount,
                hasMore: hasMore(
                    nextIndex: albumPage.nextIndex,
                    totalCount: albumPage.totalCount
                )
            )
        )
    }

    func stream(id: String, bitrate: Int = 999) async throws -> PyncmdAudio {
        try await pyncmdClient.stream(source: .joox, id: id, bitrate: bitrate)
    }

    func artworkURL(id: String, size: Int = 500) async throws -> URL {
        try await pyncmdClient.artwork(source: .joox, id: id, size: size)
    }

    func lyrics(id: String) async throws -> PyncmdLyrics {
        try await pyncmdClient.lyrics(source: .joox, id: id)
    }

    private func mapTrack(_ item: JooxCatalogTrack) -> MusicTrackSnapshot {
        let artists = item.artistList.map(mapArtist)
        let artworkURL = item.artworkURL
        let album = item.albumName.isEmpty ? nil : MusicAlbumSnapshot(
            source: .joox,
            providerID: item.albumID,
            title: item.albumName,
            artists: artists,
            artworkURL: artworkURL
        )
        return MusicTrackSnapshot(
            source: .joox,
            catalogID: item.id,
            playbackID: item.id,
            title: item.name,
            artists: artists.map(\.name),
            album: item.albumName,
            pictureID: artworkURL,
            lyricID: item.id,
            duration: item.playDuration,
            artistSnapshots: artists,
            albumSnapshot: album
        )
    }

    private func mapArtist(_ item: JooxCatalogArtist) -> MusicArtistSnapshot {
        MusicArtistSnapshot(
            source: .joox,
            providerID: item.id,
            name: item.name,
            artworkURL: item.artworkURL
        )
    }

    private func mapAlbum(_ item: JooxCatalogAlbum) -> MusicAlbumSnapshot {
        MusicAlbumSnapshot(
            source: .joox,
            providerID: item.id,
            title: item.name,
            artists: item.artistList.map(mapArtist),
            artworkURL: item.artworkURL
        )
    }

    private func hasMore(nextIndex: Int?, totalCount: Int) -> Bool {
        guard let nextIndex else { return false }
        return nextIndex < totalCount
    }

    private func searchAlbumsIfAvailable(
        _ query: String
    ) async throws -> JooxAlbumSearchPage? {
        do {
            return try await catalogClient.searchAlbums(query)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private func searchArtistsIfAvailable(
        _ query: String
    ) async throws -> JooxArtistSearchPage? {
        do {
            return try await catalogClient.searchArtists(query)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private func pageOffset(page: Int, pageSize: Int) throws -> Int {
        let (offset, overflow) = (page - 1).multipliedReportingOverflow(by: pageSize)
        guard !overflow else {
            throw MusicServiceError.requestFailed("JOOX 分页参数超出范围")
        }
        return offset
    }
}
