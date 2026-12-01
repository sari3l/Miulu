import Foundation

/// Provider identifier understood by the GD Studio (pyncmd) API.
/// This is an Unlock channel detail, not a user-selectable catalog source.
nonisolated enum PyncmdSource: String, Sendable {
    case netease
    case joox

    init?(catalogSource: CatalogSource) {
        switch catalogSource {
        case .netease: self = .netease
        case .joox: self = .joox
        default: return nil
        }
    }
}

nonisolated struct PyncmdSearchItem: Sendable {
    let id: String
    let name: String
    let artists: [String]
    let album: String
    let pictureID: String?
    let lyricID: String?
    let duration: TimeInterval
}

nonisolated struct PyncmdAudio: Sendable {
    let url: URL
    let bitrate: Int
    let size: Int64
}

nonisolated struct PyncmdLyrics: Sendable {
    let original: String
    let translated: String?
}

nonisolated enum PyncmdError: LocalizedError, Sendable {
    case invalidSource
    case invalidRequest
    case invalidResponse
    case requestRejected(String)
    case serviceUnavailable
    case streamUnavailable
    case httpStatus(Int)

    var affectsServiceAvailability: Bool {
        switch self {
        case .serviceUnavailable, .invalidResponse: true
        case .httpStatus(let status): status == 429 || status >= 500
        default: false
        }
    }

    /// Stable diagnostics without logging URLs, query text, or server payloads.
    var diagnosticCode: String {
        switch self {
        case .invalidSource: "invalid_source"
        case .invalidRequest: "invalid_request"
        case .invalidResponse: "invalid_response"
        case .requestRejected: "request_rejected"
        case .serviceUnavailable: "service_unavailable"
        case .streamUnavailable: "stream_unavailable"
        case .httpStatus: "http_error"
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidSource:
            "pyncmd 不支持该音乐来源"
        case .invalidRequest:
            "pyncmd 请求参数无效"
        case .invalidResponse:
            "pyncmd 返回了无法识别的数据"
        case .requestRejected(let detail):
            detail
        case .serviceUnavailable:
            "pyncmd 服务暂时无法访问"
        case .streamUnavailable:
            "pyncmd 未返回可用的播放地址"
        case .httpStatus(let status):
            "pyncmd 请求失败（HTTP \(status)）"
        }
    }
}

/// Complete pyncmd API transport. The live client owns an ephemeral session so
/// GD Studio never participates in account cookies or source session state.
actor PyncmdClient {
    static let shared = PyncmdClient()

    private static let apiURL = URL(string: "https://music-api.gdstudio.xyz/api.php")!
    private static let siteURL = URL(string: "https://music.gdstudio.xyz/")!
    private static let allowedBitrates: Set<Int> = [128, 192, 320, 740, 999]

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.httpCookieAcceptPolicy = .never
            configuration.httpCookieStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 12
            configuration.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: configuration)
        }
    }

    /// Validate the API response, not just DNS or the website's HTTP status.
    /// An empty search result is healthy; no stream is requested by this probe.
    func checkService() async throws {
        let data = try await request([
            "types": "search", "source": "netease", "name": "Miulu network check",
            "count": "1", "pages": "1",
        ], timeout: 3)
        _ = try decodeSearchSongs(data)
    }

    func search(
        _ query: String,
        source: PyncmdSource,
        limit: Int,
        page: Int = 1
    ) async throws -> [PyncmdSearchItem] {
        try Task.checkCancellation()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0, page > 0 else { return [] }

        let requestedLimit = min(limit, 99)
        let data = try await request([
            "types": "search",
            "source": source.rawValue,
            "name": trimmed,
            "count": String(requestedLimit),
            "pages": String(page),
        ])
        let songs = try decodeSearchSongs(data)
        // The public endpoint currently ignores `count` for some sources.
        return Array(songs.prefix(requestedLimit)).map {
            PyncmdSearchItem(
                id: $0.id,
                name: $0.name,
                artists: $0.artists,
                album: $0.album,
                pictureID: $0.pictureID.nilIfEmpty,
                lyricID: $0.lyricID.nilIfEmpty,
                duration: $0.duration ?? 0
            )
        }
    }

    func stream(
        source: PyncmdSource,
        id: String,
        bitrate: Int = 999
    ) async throws -> PyncmdAudio {
        guard Self.allowedBitrates.contains(bitrate), isValidIdentifier(id) else {
            throw PyncmdError.invalidRequest
        }
        let data = try await request([
            "types": "url",
            "source": source.rawValue,
            "id": id,
            "br": String(bitrate),
        ])
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let responseBitrateValue = positiveInteger(object["br"]),
              responseBitrateValue > 0,
              let responseBitrate = Int(exactly: responseBitrateValue),
              let responseSize = positiveInteger(object["size"]),
              responseSize > 0,
              let value = object["url"] as? String,
              let url = validatedHTTPSURL(value)
        else {
            throw PyncmdError.streamUnavailable
        }
        return PyncmdAudio(url: url, bitrate: responseBitrate, size: responseSize)
    }

    func artwork(
        source: PyncmdSource,
        id: String,
        size: Int = 500
    ) async throws -> URL {
        guard isValidIdentifier(id), (1...2_000).contains(size) else {
            throw PyncmdError.invalidRequest
        }
        let data = try await request([
            "types": "pic",
            "source": source.rawValue,
            "id": id,
            "size": String(size),
        ])
        let response = try JSONDecoder().decode(PictureResponse.self, from: data)
        guard let url = validatedHTTPSURL(response.url) else {
            throw PyncmdError.invalidResponse
        }
        return url
    }

    func lyrics(source: PyncmdSource, id: String) async throws -> PyncmdLyrics {
        guard isValidIdentifier(id) else { throw PyncmdError.invalidRequest }
        let data = try await request([
            "types": "lyric",
            "source": source.rawValue,
            "id": id,
        ])
        let response = try JSONDecoder().decode(LyricsResponse.self, from: data)
        return PyncmdLyrics(
            original: response.lyric,
            translated: response.translated?.nilIfEmpty
        )
    }

    private func request(_ parameters: [String: String], timeout: TimeInterval = 12) async throws -> Data {
        try Task.checkCancellation()
        guard var components = URLComponents(
            url: Self.apiURL,
            resolvingAgainstBaseURL: false
        ) else {
            throw PyncmdError.invalidRequest
        }
        components.queryItems = parameters
            .sorted { $0.key < $1.key }
            .map(URLQueryItem.init(name:value:))
        // URLQueryItem leaves literal '+' intact. PHP form decoding treats it
        // as a space, corrupting Base64 Joox IDs (and search terms such as C++).
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == Self.apiURL.host?.lowercased()
        else {
            throw PyncmdError.invalidRequest
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("Miulu/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.siteURL.absoluteString, forHTTPHeaderField: "Referer")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw PyncmdError.serviceUnavailable
        }

        guard let http = response as? HTTPURLResponse else {
            throw PyncmdError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw PyncmdError.httpStatus(http.statusCode)
        }
        if let detail = serviceDetail(from: data) {
            throw PyncmdError.requestRejected(detail)
        }
        guard !data.isEmpty,
              !String(decoding: data.prefix(64), as: UTF8.self)
                .localizedCaseInsensitiveContains("<!doctype html")
        else {
            throw PyncmdError.serviceUnavailable
        }
        return data
    }

    private func decodeSearchSongs(_ data: Data) throws -> [SearchSong] {
        if let songs = try? JSONDecoder().decode([SearchSong].self, from: data) {
            return songs
        }
        if let envelope = try? JSONDecoder().decode(SearchEnvelope.self, from: data) {
            return envelope.data
        }
        throw PyncmdError.invalidResponse
    }

    private func serviceDetail(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let detail = object["detail"]
        else { return nil }
        if let text = detail as? String, !text.isEmpty { return text }
        if JSONSerialization.isValidJSONObject(detail),
           let encoded = try? JSONSerialization.data(withJSONObject: detail),
           let text = String(data: encoded, encoding: .utf8),
           !text.isEmpty {
            return text
        }
        return PyncmdError.invalidResponse.localizedDescription
    }

    private func validatedHTTPSURL(_ value: String) -> URL? {
        guard let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false,
              url.user == nil,
              url.password == nil
        else { return nil }
        return url
    }

    private func isValidIdentifier(_ value: String) -> Bool {
        !value.isEmpty
            && value.count <= 512
            && value.unicodeScalars.allSatisfy {
                !CharacterSet.controlCharacters.contains($0)
            }
    }

    private func positiveInteger(_ value: Any?) -> Int64? {
        if let value = value as? Int64 { return value }
        if let value = value as? Int { return Int64(value) }
        if let value = value as? Double,
           value.isFinite,
           value.rounded(.towardZero) == value,
           value <= Double(Int64.max),
           value >= Double(Int64.min) {
            return Int64(value)
        }
        if let value = value as? String { return Int64(value) }
        return nil
    }
}

nonisolated private struct SearchEnvelope: Decodable {
    let data: [SearchSong]
}

nonisolated private struct SearchSong: Decodable {
    let id: String
    let name: String
    let artists: [String]
    let album: String
    let pictureID: String
    let lyricID: String
    let duration: TimeInterval?

    private enum CodingKeys: String, CodingKey {
        case id, name, artist, album
        case pictureID = "pic_id"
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
            artists = list
        } else if let value = try? container.decode(String.self, forKey: .artist) {
            artists = value.isEmpty ? [] : [value]
        } else {
            artists = []
        }
        album = try container.decodeIfPresent(String.self, forKey: .album) ?? ""
        pictureID = try container.decodeFlexibleStringIfPresent(forKey: .pictureID) ?? ""
        lyricID = try container.decodeFlexibleStringIfPresent(forKey: .lyricID) ?? ""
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

nonisolated private struct PictureResponse: Decodable {
    let url: String
}

nonisolated private struct LyricsResponse: Decodable {
    let lyric: String
    let translated: String?

    private enum CodingKeys: String, CodingKey {
        case lyric
        case translated = "tlyric"
    }
}

nonisolated private extension KeyedDecodingContainer {
    func decodeFlexibleString(forKey key: Key) throws -> String {
        if let value = try? decode(String.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return String(value) }
        if let value = try? decode(Double.self, forKey: key) { return String(value) }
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
