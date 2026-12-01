import Foundation
import MusicKit

/// Read-only catalog data. Every entry checks the Labs switch and device
/// consent; browsing must never request permission or mutate the user's library.
nonisolated enum AppleMusicCatalog {
    static func requireAccess() async throws {
        guard await MusicExperimentStore.shared.appleMusicEnabled else { throw MusicServiceError.sourceUnavailable }
        try Task.checkCancellation()
        try AppleMusicAccessError.requireAuthorization()
    }

    static func track(_ song: MusicKit.Song) -> MusicTrackSnapshot {
        MusicTrackSnapshot(source: .appleMusic, catalogID: song.id.rawValue, playbackID: song.id.rawValue,
            title: song.title, artists: song.artists?.map(\.name) ?? [song.artistName], album: song.albumTitle ?? "",
            pictureID: song.artwork?.url(width: 600, height: 600)?.absoluteString, lyricID: nil, duration: song.duration ?? 0,
            artistSnapshots: song.artists?.map(artist), albumSnapshot: song.albums?.first.map(album))
    }

    static func artist(_ value: MusicKit.Artist) -> MusicArtistSnapshot {
        .init(source: .appleMusic, providerID: value.id.rawValue, name: value.name,
              artworkURL: value.artwork?.url(width: 600, height: 600)?.absoluteString)
    }

    static func album(_ value: MusicKit.Album) -> MusicAlbumSnapshot {
        .init(source: .appleMusic, providerID: value.id.rawValue, title: value.title,
              artists: value.artists?.map(artist) ?? [.init(source: .appleMusic, providerID: "display:\(value.artistName)", name: value.artistName)],
              artworkURL: value.artwork?.url(width: 600, height: 600)?.absoluteString, releaseDate: value.releaseDate)
    }

    static func playlist(_ value: MusicKit.Playlist) -> MusicPlaylistSnapshot {
        .init(source: .appleMusic, externalID: value.id.rawValue, title: value.name,
              subtitle: value.curatorName ?? "Apple Music", artworkURL: value.artwork?.url(width: 600, height: 600)?.absoluteString,
              trackCount: value.tracks?.count ?? 0, ownerAccountID: "", isEditable: false)
    }

    static func songs(_ tracks: [MusicKit.Track]) -> [MusicTrackSnapshot] {
        tracks.compactMap { if case .song(let song) = $0 { return track(song) }; return nil }
    }

    static func page<Item: MusicItem & Decodable>(_ collection: MusicItemCollection<Item>?, number: Int, limit: Int) async throws -> MusicCatalogPage<Item> {
        guard var batch = collection else { return .init(items: [], page: max(1, number), pageSize: max(1, limit), totalCount: 0, hasMore: false) }
        let count = min(100, max(1, limit)), offset = (max(1, number) - 1) * min(100, max(1, limit))
        var values = Array(batch)
        while values.count < offset + count, batch.hasNextBatch {
            guard let next = try await batch.nextBatch(), !next.isEmpty else { break }
            try await requireAccess()
            batch = next
            values.append(contentsOf: next)
        }
        return .init(items: Array(values.dropFirst(offset).prefix(count)), page: max(1, number), pageSize: count, totalCount: batch.hasNextBatch ? nil : values.count, hasMore: values.count > offset + count || batch.hasNextBatch)
    }

    static func categories() async throws -> [SearchBrowseCategory] {
        try await requireAccess()
        let storefront = try await MusicDataRequest.currentCountryCode.lowercased()
        let url = URL(string: "https://api.music.apple.com/v1/catalog/\(storefront)/genres")!
        let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
        try await requireAccess()
        struct GenreResponse: Decodable { let data: [Resource] }
        struct Resource: Decodable { let id: String; let attributes: Attributes }
        struct Attributes: Decodable { let name: String }
        return try JSONDecoder().decode(GenreResponse.self, from: response.data).data
            .filter { $0.id != "34" }
            .map { SearchBrowseCategory(source: .appleMusic, providerID: $0.id, title: $0.attributes.name, group: "流派") }
    }

    static func playlists(category: SearchBrowseCategory?, page: Int = 0, limit: Int = 24, theme: MusicDiscoveryTheme? = nil) async throws -> [MusicPlaylistSnapshot] {
        try await requireAccess()
        let size = min(25, max(1, limit))
        let values: [MusicKit.Playlist]
        if let term = theme?.categoryNames.first {
            var query = MusicCatalogSearchRequest(term: term, types: [MusicKit.Playlist.self])
            query.limit = size
            query.offset = max(0, page) * size
            values = Array(try await query.response().playlists)
        } else {
            let genre: MusicKit.Genre?
            if let category {
                genre = try await MusicCatalogResourceRequest<MusicKit.Genre>(matching: \.id, equalTo: MusicItemID(category.providerID)).response().items.first
            } else { genre = nil }
            var request = MusicCatalogChartsRequest(genre: genre, types: [MusicKit.Playlist.self])
            request.limit = size
            request.offset = max(0, page) * size
            do {
                let charted = try await request.response().playlistCharts.flatMap { $0.items }
                if charted.isEmpty, let category {
                    var search = MusicCatalogSearchRequest(term: category.title, types: [MusicKit.Playlist.self])
                    search.limit = size; search.offset = max(0, page) * size
                    values = Array(try await search.response().playlists)
                } else { values = charted }
            } catch {
                guard let category else { throw error }
                try await requireAccess()
                var search = MusicCatalogSearchRequest(term: category.title, types: [MusicKit.Playlist.self])
                search.limit = size; search.offset = max(0, page) * size
                values = Array(try await search.response().playlists)
            }
        }
        try await requireAccess()
        return values.map(playlist)
    }

    static func recommendations() async throws -> MusicHomeRecommendations {
        try await requireAccess()
        var request = MusicPersonalRecommendationsRequest()
        request.limit = 10
        let response = try await request.response()
        try await requireAccess()
        var seen = Set<MusicItemID>()
        let playlists = response.recommendations.flatMap { $0.playlists }.filter { seen.insert($0.id).inserted }
        return .init(playlists: playlists.map(playlist), tracks: [])
    }
}

extension AppleMusicService: MusicCatalogDetailService, MusicPublicPlaylistSourceService,
    MusicDiscoverySourceService, MusicAlbumDiscoverySourceService {
    func albumTracks(id: String, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        try await AppleMusicCatalog.requireAccess()
        guard let album = try await MusicCatalogResourceRequest<MusicKit.Album>(matching: \.id, equalTo: MusicItemID(id)).response().items.first else { throw MusicServiceError.sourceUnavailable }
        let loaded = try await album.with(.tracks)
        let values = try await AppleMusicCatalog.page(loaded.tracks, number: page, limit: limit)
        try await AppleMusicCatalog.requireAccess()
        return .init(items: AppleMusicCatalog.songs(values.items), page: values.page, pageSize: values.pageSize, totalCount: values.totalCount, hasMore: values.hasMore)
    }

    func artistContent(id: String, page: Int, limit: Int) async throws -> MusicArtistContent {
        try await AppleMusicCatalog.requireAccess()
        guard let artist = try await MusicCatalogResourceRequest<MusicKit.Artist>(matching: \.id, equalTo: MusicItemID(id)).response().items.first else { throw MusicServiceError.sourceUnavailable }
        let loaded = try await artist.with(.topSongs, .albums)
        let tracks = try await AppleMusicCatalog.page(loaded.topSongs, number: page, limit: limit)
        let albums = try await AppleMusicCatalog.page(loaded.albums, number: page, limit: limit)
        try await AppleMusicCatalog.requireAccess()
        return .init(tracks: .init(items: tracks.items.map(AppleMusicCatalog.track), page: tracks.page, pageSize: tracks.pageSize, totalCount: tracks.totalCount, hasMore: tracks.hasMore),
                     albums: .init(items: albums.items.map(AppleMusicCatalog.album), page: albums.page, pageSize: albums.pageSize, totalCount: albums.totalCount, hasMore: albums.hasMore))
    }

    func publicPlaylistTracks(id: String) async throws -> [MusicTrackSnapshot] {
        try await AppleMusicCatalog.requireAccess()
        guard let playlist = try await MusicCatalogResourceRequest<MusicKit.Playlist>(matching: \.id, equalTo: MusicItemID(id)).response().items.first else { throw MusicServiceError.sourceUnavailable }
        let loaded = try await playlist.with(.tracks)
        var batch = loaded.tracks
        var values: [MusicTrackSnapshot] = []
        while let current = batch {
            values.append(contentsOf: AppleMusicCatalog.songs(Array(current)))
            guard current.hasNextBatch else { break }
            batch = try await current.nextBatch()
            try await AppleMusicCatalog.requireAccess()
        }
        try await AppleMusicCatalog.requireAccess()
        return values
    }

    func newReleaseTracks() async throws -> [MusicTrackSnapshot] {
        try await AppleMusicCatalog.requireAccess()
        var request = MusicCatalogChartsRequest(types: [MusicKit.Song.self])
        request.limit = 50
        let values = try await request.response().songCharts.flatMap { $0.items }
        try await AppleMusicCatalog.requireAccess()
        let since = Date.now.addingTimeInterval(-60 * 86_400)
        return values.filter { ($0.releaseDate ?? .distantPast) >= since && ($0.releaseDate ?? .distantFuture) <= .now }.map(AppleMusicCatalog.track)
    }

    func newReleaseAlbums() async throws -> [MusicAlbumSnapshot] {
        try await AppleMusicCatalog.requireAccess()
        var request = MusicCatalogChartsRequest(types: [MusicKit.Album.self])
        request.limit = 50
        let values = try await request.response().albumCharts.flatMap { $0.items }
        try await AppleMusicCatalog.requireAccess()
        let since = Date.now.addingTimeInterval(-60 * 86_400)
        return values.filter { ($0.releaseDate ?? .distantPast) >= since && ($0.releaseDate ?? .distantFuture) <= .now }.sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }.map(AppleMusicCatalog.album)
    }
}
