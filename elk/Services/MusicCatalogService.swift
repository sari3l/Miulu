import Foundation

nonisolated struct CatalogSearchTrack: Identifiable, Hashable, Sendable {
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
}

nonisolated struct SourceSearchResult: Identifiable, Equatable, Sendable {
    let source: CatalogSource
    let tracks: [CatalogSearchTrack]
    let errorMessage: String?

    var id: CatalogSource { source }
}

nonisolated protocol MusicCatalogProvider: Sendable {
    var source: CatalogSource { get }
    func search(_ query: String, limit: Int) async -> SourceSearchResult
}

nonisolated struct MusicCatalogService: Sendable {
    private let providers: [any MusicCatalogProvider]

    init(client: GDStudioClient = .shared) {
        providers = [GDStudioCatalogProvider(source: .netease, client: client)]
    }

    init(providers: [any MusicCatalogProvider]) {
        self.providers = providers
    }

    var availableSources: Set<CatalogSource> {
        Set(providers.map(\.source))
    }

    func search(
        _ query: String,
        sources: [CatalogSource],
        limit: Int = 12
    ) async -> [SourceSearchResult] {
        let requested = providers.filter { sources.contains($0.source) }
        return await withTaskGroup(of: SourceSearchResult.self) { group in
            for provider in requested {
                group.addTask {
                    await provider.search(query, limit: limit)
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

    private func sourceOrder(_ source: CatalogSource) -> Int {
        CatalogSource.remoteSources.firstIndex(of: source) ?? .max
    }
}

nonisolated struct GDStudioCatalogProvider: MusicCatalogProvider {
    let source: CatalogSource
    let client: GDStudioClient

    func search(_ query: String, limit: Int) async -> SourceSearchResult {
        do {
            let tracks = try await client.search(query, source: source, limit: limit)
            return SourceSearchResult(source: source, tracks: tracks, errorMessage: nil)
        } catch is CancellationError {
            return SourceSearchResult(source: source, tracks: [], errorMessage: nil)
        } catch {
            return SourceSearchResult(
                source: source,
                tracks: [],
                errorMessage: error.localizedDescription
            )
        }
    }
}

nonisolated struct GDStudioConfiguration: Sendable {
    let apiURL: URL
    let siteURL: URL

    static var live: GDStudioConfiguration {
        let environment = ProcessInfo.processInfo.environment
        let info = Bundle.main.infoDictionary ?? [:]
        let apiString = environment["GDSTUDIO_API_URL"]
            ?? info["GDStudioAPIURL"] as? String
            ?? "https://music-api.gdstudio.xyz/api.php"
        let siteString = environment["GDSTUDIO_SITE_URL"]
            ?? info["GDStudioSiteURL"] as? String
            ?? "https://music.gdstudio.xyz"

        return GDStudioConfiguration(
            apiURL: URL(string: apiString) ?? URL(string: "https://music-api.gdstudio.xyz/api.php")!,
            siteURL: URL(string: siteString) ?? URL(string: "https://music.gdstudio.xyz")!
        )
    }
}

nonisolated enum GDStudioError: LocalizedError, Sendable {
    case invalidSource
    case invalidResponse
    case requestRejected(String)
    case serviceUnavailable
    case streamUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidSource:
            "该音乐来源尚未配置"
        case .invalidResponse:
            "音乐服务返回了无法识别的数据"
        case .requestRejected(let detail):
            detail
        case .serviceUnavailable:
            "GD 音乐台暂时无法访问"
        case .streamUnavailable:
            "该歌曲当前没有可用音源"
        }
    }
}

actor GDStudioClient {
    static let shared = GDStudioClient()

    private let configuration: GDStudioConfiguration
    private let session: URLSession

    init(
        configuration: GDStudioConfiguration = .live,
        session: URLSession? = nil
    ) {
        self.configuration = configuration
        if let session {
            self.session = session
        } else {
            let sessionConfiguration = URLSessionConfiguration.ephemeral
            sessionConfiguration.timeoutIntervalForRequest = 10
            sessionConfiguration.timeoutIntervalForResource = 15
            sessionConfiguration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: sessionConfiguration)
        }
    }

    func search(
        _ query: String,
        source: CatalogSource,
        limit: Int
    ) async throws -> [CatalogSearchTrack] {
        guard let sourceID = source.gdStudioIdentifier else {
            throw GDStudioError.invalidSource
        }
        let data = try await request([
            "types": "search",
            "source": sourceID,
            "name": query,
            "count": String(min(max(limit, 1), 20)),
            "pages": "1",
        ])
        let songs = try decodeSearchSongs(data)
        return songs.map { song in
            let itemSource = CatalogSource(gdStudioIdentifier: song.source) ?? source
            let duration = song.duration.map {
                itemSource == .spotify ? $0 / 1000 : $0
            } ?? 0
            return CatalogSearchTrack(
                source: itemSource,
                catalogID: song.id,
                playbackID: song.urlID.isEmpty ? song.id : song.urlID,
                title: song.name,
                artists: song.artist,
                album: song.album,
                pictureID: song.picID.nilIfEmpty,
                lyricID: song.lyricID.nilIfEmpty,
                duration: duration
            )
        }
    }

    func streamURL(
        source: CatalogSource,
        id: String,
        bitrate: Int = 320
    ) async throws -> URL {
        guard let sourceID = source.gdStudioIdentifier else {
            throw GDStudioError.invalidSource
        }
        let data = try await request([
            "types": "url",
            "source": sourceID,
            "id": id,
            "br": String(bitrate),
        ])
        let result = try JSONDecoder().decode(GDAudioResult.self, from: data)
        guard result.br > 0, result.size > 0, !result.url.isEmpty else {
            throw GDStudioError.streamUnavailable
        }
        let secureURL = result.url.hasPrefix("http://")
            ? "https://" + result.url.dropFirst("http://".count)
            : result.url
        guard let url = URL(string: String(secureURL)) else {
            throw GDStudioError.invalidResponse
        }
        return url
    }

    func artworkURL(source: CatalogSource, id: String, size: Int = 500) async throws -> URL {
        guard let sourceID = source.gdStudioIdentifier else {
            throw GDStudioError.invalidSource
        }
        let data = try await request([
            "types": "pic",
            "source": sourceID,
            "id": id,
            "size": String(size),
        ])
        let result = try JSONDecoder().decode(GDPictureResult.self, from: data)
        guard let url = URL(string: result.url), !result.url.isEmpty else {
            throw GDStudioError.invalidResponse
        }
        return url
    }

    func lyrics(source: CatalogSource, id: String) async throws -> String {
        guard let sourceID = source.gdStudioIdentifier else {
            throw GDStudioError.invalidSource
        }
        let data = try await request([
            "types": "lyric",
            "source": sourceID,
            "id": id,
        ])
        let result = try JSONDecoder().decode(GDLyricResult.self, from: data)
        return result.lyric
    }

    private func request(_ parameters: [String: String]) async throws -> Data {
        try Task.checkCancellation()
        guard var components = URLComponents(
            url: configuration.apiURL,
            resolvingAgainstBaseURL: false
        ) else {
            throw GDStudioError.invalidResponse
        }
        components.queryItems = parameters
            .sorted { $0.key < $1.key }
            .map(URLQueryItem.init(name:value:))
        guard let url = components.url else {
            throw GDStudioError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("Elk/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(configuration.siteURL.absoluteString, forHTTPHeaderField: "Referer")

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw GDStudioError.serviceUnavailable
        }

        guard let http = response as? HTTPURLResponse else {
            throw GDStudioError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = serviceDetail(from: data)
            if http.statusCode == 400,
               detail.localizedCaseInsensitiveContains("source"),
               detail.localizedCaseInsensitiveContains("support") {
                throw GDStudioError.requestRejected("当前未由 GD 音乐台公共接口开放")
            }
            throw GDStudioError.requestRejected(
                detail.isEmpty ? "音乐服务请求失败（\(http.statusCode)）" : detail
            )
        }
        guard !data.isEmpty,
              !String(decoding: data.prefix(32), as: UTF8.self).contains("<!DOCTYPE html")
        else {
            throw GDStudioError.serviceUnavailable
        }
        return data
    }

    private func decodeSearchSongs(_ data: Data) throws -> [GDSearchSong] {
        if let songs = try? JSONDecoder().decode([GDSearchSong].self, from: data) {
            return songs
        }
        if let envelope = try? JSONDecoder().decode(GDSearchEnvelope.self, from: data) {
            return envelope.data
        }
        throw GDStudioError.invalidResponse
    }

    private func serviceDetail(from data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let detail = object["detail"]
        else { return "" }
        if let detail = detail as? String { return detail }
        if let encoded = try? JSONSerialization.data(withJSONObject: detail),
           let text = String(data: encoded, encoding: .utf8) {
            return text
        }
        return ""
    }
}

nonisolated private struct GDSearchEnvelope: Decodable {
    let data: [GDSearchSong]
}

nonisolated private struct GDSearchSong: Decodable {
    let id: String
    let name: String
    let artist: [String]
    let album: String
    let picID: String
    let urlID: String
    let lyricID: String
    let source: String
    let duration: Double?

    private enum CodingKeys: String, CodingKey {
        case id, name, artist, album, source
        case picID = "pic_id"
        case urlID = "url_id"
        case lyricID = "lyric_id"
        case extraData = "extra_data"
    }

    nonisolated private struct ExtraData: Decodable {
        let duration: FlexibleDouble?
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeFlexibleString(forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "未知歌曲"
        if let list = try? container.decode([String].self, forKey: .artist) {
            artist = list
        } else if let value = try? container.decode(String.self, forKey: .artist) {
            artist = value.isEmpty ? [] : [value]
        } else {
            artist = []
        }
        album = try container.decodeIfPresent(String.self, forKey: .album) ?? ""
        picID = try container.decodeFlexibleStringIfPresent(forKey: .picID) ?? ""
        urlID = try container.decodeFlexibleStringIfPresent(forKey: .urlID) ?? id
        lyricID = try container.decodeFlexibleStringIfPresent(forKey: .lyricID) ?? ""
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        duration = try container.decodeIfPresent(ExtraData.self, forKey: .extraData)?.duration?.value
    }
}

nonisolated private struct FlexibleDouble: Decodable {
    let value: Double

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Double.self) {
            self.value = value
        } else if let value = try? container.decode(String.self), let number = Double(value) {
            self.value = number
        } else {
            throw DecodingError.typeMismatch(
                Double.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Expected a number")
            )
        }
    }
}

nonisolated private struct GDAudioResult: Decodable {
    let url: String
    let br: Int
    let size: Int64
}

nonisolated private struct GDPictureResult: Decodable {
    let url: String
}

nonisolated private struct GDLyricResult: Decodable {
    let lyric: String
}

nonisolated private extension CatalogSource {
    init?(gdStudioIdentifier: String) {
        switch gdStudioIdentifier {
        case "netease": self = .netease
        case "tencent", "qq": self = .qq
        case "spotify": self = .spotify
        default: return nil
        }
    }
}

nonisolated private extension KeyedDecodingContainer {
    func decodeFlexibleString(forKey key: Key) throws -> String {
        if let value = try? decode(String.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return String(value) }
        if let value = try? decode(Double.self, forKey: key) { return String(Int(value)) }
        throw DecodingError.typeMismatch(
            String.self,
            .init(codingPath: codingPath + [key], debugDescription: "Expected a string or number")
        )
    }

    func decodeFlexibleStringIfPresent(forKey key: Key) throws -> String? {
        guard contains(key), (try? decodeNil(forKey: key)) != true else { return nil }
        return try decodeFlexibleString(forKey: key)
    }
}

nonisolated private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
