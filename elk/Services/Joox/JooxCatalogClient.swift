import Foundation

/// Read-only access to JOOX's public catalog endpoints.
///
/// The host is intentionally fixed here. Playback, artwork fallback, and
/// lyrics remain owned by `PyncmdClient`; this client only reads catalog data.
actor JooxCatalogClient {
    static let shared = JooxCatalogClient()

    private static let scheme = "https"
    private static let host = "cache.api.joox.com"
    private static let country = "hk"
    private static let language = "zh_TW"

    private let session: URLSession
    private let decoder = JSONDecoder()

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 30
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: configuration)
        }
    }

    func search(_ query: String) async throws -> JooxSearchPage {
        let response: TrackSearchResponse = try await searchResponse(
            query,
            type: 0
        )
        try response.validate()
        return JooxSearchPage(
            tracks: response.tracks.compactMap(\.track),
            hasMore: response.hasMore ?? false
        )
    }

    func searchAlbums(_ query: String) async throws -> JooxAlbumSearchPage {
        let response: AlbumSearchResponse = try await searchResponse(
            query,
            type: 1
        )
        try response.validate()
        return JooxAlbumSearchPage(
            albums: response.albums,
            hasMore: response.hasMore ?? false
        )
    }

    func searchArtists(_ query: String) async throws -> JooxArtistSearchPage {
        let response: ArtistSearchResponse = try await searchResponse(
            query,
            type: 2
        )
        try response.validate()
        return JooxArtistSearchPage(
            artists: response.artists,
            hasMore: response.hasMore ?? false
        )
    }

    func searchSuggestions(_ query: String) async throws -> [JooxSearchHintItem] {
        let response: SearchHintResponse = try await get(
            path: "/openjoox/v3/search_hint",
            queryItems: [
                URLQueryItem(name: "country", value: Self.country),
                URLQueryItem(name: "lang", value: Self.language),
                URLQueryItem(name: "keyword", value: query),
            ]
        )
        try response.validate()
        return response.items
    }

    private func searchResponse<Response: Decodable>(
        _ query: String,
        type: Int
    ) async throws -> Response {
        try await get(
            path: "/openjoox/v2/search_type",
            queryItems: [
                URLQueryItem(name: "country", value: Self.country),
                URLQueryItem(name: "lang", value: Self.language),
                URLQueryItem(name: "key", value: query),
                URLQueryItem(name: "type", value: String(type))
            ]
        )
    }

    func albumTracks(
        id: String,
        index: Int,
        limit: Int
    ) async throws -> JooxTrackPage {
        let response: AlbumTracksResponse = try await get(
            pathSegments: ["openjoox", "v1", "album", id, "tracks"],
            queryItems: paginationQueryItems(index: index, limit: limit)
        )
        return JooxTrackPage(response.tracks)
    }

    func artistTracks(
        id: String,
        index: Int,
        limit: Int
    ) async throws -> JooxTrackPage {
        let response: ArtistTracksResponse = try await get(
            pathSegments: ["openjoox", "v1", "artist", id, "tracks"],
            queryItems: paginationQueryItems(index: index, limit: limit)
        )
        return JooxTrackPage(response.tracks)
    }

    func artistAlbums(
        id: String,
        index: Int,
        limit: Int
    ) async throws -> JooxAlbumPage {
        let response: ArtistAlbumsResponse = try await get(
            pathSegments: ["openjoox", "v1", "artist", id, "albums"],
            queryItems: paginationQueryItems(index: index, limit: limit)
        )
        return JooxAlbumPage(response.albums)
    }

    private func paginationQueryItems(index: Int, limit: Int) -> [URLQueryItem] {
        [
            URLQueryItem(name: "country", value: Self.country),
            URLQueryItem(name: "lang", value: Self.language),
            URLQueryItem(name: "index", value: String(max(index, 0))),
            URLQueryItem(name: "num", value: String(max(limit, 1)))
        ]
    }

    private func get<Response: Decodable>(
        path: String,
        queryItems: [URLQueryItem]
    ) async throws -> Response {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        components.path = path
        components.queryItems = queryItems
        return try await get(components)
    }

    private func get<Response: Decodable>(
        pathSegments: [String],
        queryItems: [URLQueryItem]
    ) async throws -> Response {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        components.percentEncodedPath = "/" + pathSegments
            .map(Self.percentEncodedPathSegment)
            .joined(separator: "/")
        components.queryItems = queryItems
        return try await get(components)
    }

    private func get<Response: Decodable>(
        _ components: URLComponents
    ) async throws -> Response {
        try Task.checkCancellation()
        guard let url = components.url,
              url.scheme == Self.scheme,
              url.host == Self.host
        else {
            throw MusicServiceError.requestFailed("无法构造 JOOX 请求")
        }

        do {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("https://www.joox.com/", forHTTPHeaderField: "Referer")

            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.url?.scheme == Self.scheme,
                  httpResponse.url?.host == Self.host
            else {
                throw MusicServiceError.invalidResponse
            }
            guard (200..<300).contains(httpResponse.statusCode) else {
                throw MusicServiceError.requestFailed(
                    "JOOX 请求失败（HTTP \(httpResponse.statusCode)）"
                )
            }
            do {
                return try decoder.decode(Response.self, from: data)
            } catch {
                throw MusicServiceError.invalidResponse
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as MusicServiceError {
            throw error
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled {
                throw CancellationError()
            }
            throw MusicServiceError.transientNetwork(error.localizedDescription)
        } catch {
            throw MusicServiceError.requestFailed(error.localizedDescription)
        }
    }

    private static func percentEncodedPathSegment(_ value: String) -> String {
        value.addingPercentEncoding(
            withAllowedCharacters: CharacterSet.alphanumerics.union(
                CharacterSet(charactersIn: "-._~")
            )
        ) ?? ""
    }
}

nonisolated struct JooxSearchPage: Sendable {
    let tracks: [JooxCatalogTrack]
    let hasMore: Bool
}

nonisolated struct JooxAlbumSearchPage: Sendable {
    let albums: [JooxCatalogAlbum]
    let hasMore: Bool
}

nonisolated struct JooxArtistSearchPage: Sendable {
    let artists: [JooxCatalogArtist]
    let hasMore: Bool
}

nonisolated struct JooxSearchHintItem: Decodable, Sendable {
    let type: Int
    let singer: JooxCatalogArtist?
    let prompt: JooxSearchPrompt?
    let isBestMatch: Bool

    private enum CodingKeys: String, CodingKey {
        case type, singer
        case prompt = "prompt_info"
        case isBestMatch = "is_bestmatch"
    }
}

nonisolated struct JooxSearchPrompt: Decodable, Sendable {
    let id: String
    let name: String
}

nonisolated struct JooxTrackPage: Sendable {
    let tracks: [JooxCatalogTrack]
    let nextIndex: Int?
    let totalCount: Int

    fileprivate init(_ container: JooxItemContainer<JooxCatalogTrack>) {
        tracks = container.items
        nextIndex = container.nextIndex
        totalCount = container.totalCount
    }
}

nonisolated struct JooxAlbumPage: Sendable {
    let albums: [JooxCatalogAlbum]
    let nextIndex: Int?
    let totalCount: Int

    fileprivate init(_ container: JooxItemContainer<JooxCatalogAlbum>) {
        albums = container.items
        nextIndex = container.nextIndex
        totalCount = container.totalCount
    }
}

nonisolated struct JooxCatalogTrack: Decodable, Sendable {
    let albumID: String
    let id: String
    let name: String
    let albumName: String
    let artistList: [JooxCatalogArtist]
    let playDuration: Double
    let images: [JooxCatalogImage]

    var artworkURL: String? {
        images.max { lhs, rhs in
            (lhs.width * lhs.height) < (rhs.width * rhs.height)
        }?.url
    }

    private enum CodingKeys: String, CodingKey {
        case albumID = "album_id"
        case id
        case name
        case albumName = "album_name"
        case artistList = "artist_list"
        case playDuration = "play_duration"
        case images
    }
}

nonisolated struct JooxCatalogArtist: Decodable, Sendable {
    let id: String
    let name: String
    let images: [JooxCatalogImage]

    var artworkURL: String? {
        images.max { lhs, rhs in
            (lhs.width * lhs.height) < (rhs.width * rhs.height)
        }?.url
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case images
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        images = try container.decodeIfPresent(
            [JooxCatalogImage].self,
            forKey: .images
        ) ?? []
    }
}

nonisolated struct JooxCatalogAlbum: Decodable, Sendable {
    let id: String
    let name: String
    let artistList: [JooxCatalogArtist]
    let images: [JooxCatalogImage]

    var artworkURL: String? {
        images.max { lhs, rhs in
            (lhs.width * lhs.height) < (rhs.width * rhs.height)
        }?.url
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case artistList = "artist_list"
        case images
    }
}

nonisolated struct JooxCatalogImage: Decodable, Sendable {
    let width: Int
    let height: Int
    let url: String
}

nonisolated private struct TrackSearchResponse: Decodable {
    let error: String?
    let errorCode: Int?
    let hasMore: Bool?
    let tracks: [JooxSearchTrackGroup]

    func validate() throws {
        guard errorCode == nil || errorCode == 0 else {
            let message = error?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MusicServiceError.requestFailed(
                message.flatMap { $0.isEmpty ? nil : $0 }
                    ?? "JOOX 搜索失败（代码 \(errorCode ?? -1)）"
            )
        }
    }

    private enum CodingKeys: String, CodingKey {
        case error
        case errorCode = "error_code"
        case hasMore = "has_more"
        case tracks
    }
}

nonisolated private struct AlbumSearchResponse: Decodable {
    let error: String?
    let errorCode: Int?
    let hasMore: Bool?
    let albums: [JooxCatalogAlbum]

    func validate() throws {
        guard errorCode == nil || errorCode == 0 else {
            let message = error?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MusicServiceError.requestFailed(
                message.flatMap { $0.isEmpty ? nil : $0 }
                    ?? "JOOX 专辑搜索失败（代码 \(errorCode ?? -1)）"
            )
        }
    }

    private enum CodingKeys: String, CodingKey {
        case error
        case errorCode = "error_code"
        case hasMore = "has_more"
        case albums
    }
}

nonisolated private struct ArtistSearchResponse: Decodable {
    let error: String?
    let errorCode: Int?
    let hasMore: Bool?
    let artists: [JooxCatalogArtist]

    func validate() throws {
        guard errorCode == nil || errorCode == 0 else {
            let message = error?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MusicServiceError.requestFailed(
                message.flatMap { $0.isEmpty ? nil : $0 }
                    ?? "JOOX 艺人搜索失败（代码 \(errorCode ?? -1)）"
            )
        }
    }

    private enum CodingKeys: String, CodingKey {
        case error
        case errorCode = "error_code"
        case hasMore = "has_more"
        case artists
    }
}

nonisolated private struct SearchHintResponse: Decodable {
    let error: String?
    let errorCode: Int?
    let items: [JooxSearchHintItem]

    func validate() throws {
        guard errorCode == nil || errorCode == 0 else {
            let message = error?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MusicServiceError.requestFailed(
                message.flatMap { $0.isEmpty ? nil : $0 }
                    ?? "JOOX 搜索建议失败（代码 \(errorCode ?? -1)）"
            )
        }
    }

    private enum CodingKeys: String, CodingKey {
        case error
        case errorCode = "error_code"
        case items = "item_list"
    }
}

nonisolated private struct JooxSearchTrackGroup: Decodable {
    let track: JooxCatalogTrack?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let tracks = try? container.decode([JooxCatalogTrack].self) {
            track = tracks.first
        } else {
            track = try container.decode(JooxCatalogTrack.self)
        }
    }
}

nonisolated private struct AlbumTracksResponse: Decodable {
    let tracks: JooxItemContainer<JooxCatalogTrack>
}

nonisolated private struct ArtistTracksResponse: Decodable {
    let tracks: JooxItemContainer<JooxCatalogTrack>
}

nonisolated private struct ArtistAlbumsResponse: Decodable {
    let albums: JooxItemContainer<JooxCatalogAlbum>
}

nonisolated private struct JooxItemContainer<Item: Decodable & Sendable>: Decodable, Sendable {
    let items: [Item]
    let nextIndex: Int?
    let totalCount: Int

    private enum CodingKeys: String, CodingKey {
        case items
        case nextIndex = "next_index"
        case totalCount = "total_count"
    }
}
