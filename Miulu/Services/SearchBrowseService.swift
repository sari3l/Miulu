import Foundation

nonisolated struct SearchBrowseCategory: Identifiable, Hashable, Sendable {
    let source: CatalogSource
    let providerID: String
    let title: String
    let group: String
    var id: String { "\(source.rawValue):\(providerID)" }
}

/// Public provider catalogues. No account cookies or third-party API proxy.
nonisolated struct SearchBrowseService: Sendable {
    private static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    // With approachable concurrency, a plain nonisolated async method can
    // inherit the caller's actor. Keep JSON parsing and mapping off the UI actor.
    @concurrent
    func categories(source: CatalogSource) async throws -> [SearchBrowseCategory]? {
        switch source {
        case .appleMusic:
            return try await AppleMusicCatalog.categories()
        case .netease:
            let body = try await request("https://music.163.com/api/playlist/catalogue", source: source)
            guard let items = body["sub"] as? [[String: Any]],
                  let groups = body["categories"] as? [String: String] else { throw MusicServiceError.invalidResponse }
            return items.compactMap { item in
                guard let name = item["name"] as? String else { return nil }
                let group = groups[String(item["category"] as? Int ?? -1)] ?? "音乐"
                return SearchBrowseCategory(source: source, providerID: name, title: name, group: group)
            }
        case .qq:
            let body = try await request("https://c.y.qq.com/splcloud/fcgi-bin/fcg_get_diss_tag_conf.fcg", source: source)
            guard let data = body["data"] as? [String: Any],
                  let groups = data["categories"] as? [[String: Any]] else { throw MusicServiceError.invalidResponse }
            return groups.flatMap { group -> [SearchBrowseCategory] in
                let items = group["items"] as? [[String: Any]] ?? []
                return items.compactMap { item in
                    guard item["usable"] as? Int == 1,
                          let id = item["categoryId"] as? Int,
                          let title = item["categoryName"] as? String else { return nil }
                    return SearchBrowseCategory(source: source, providerID: String(id), title: Self.displayTitle(title),
                                                group: group["categoryGroupName"] as? String ?? "音乐")
                }
            }
        default:
            return nil
        }
    }

    @concurrent
    func playlists(category: SearchBrowseCategory, page: Int, limit: Int = 30) async throws -> [MusicPlaylistSnapshot] {
        let limit = min(30, max(1, limit))
        let source = category.source
        if source == .appleMusic {
            return try await AppleMusicCatalog.playlists(category: category, page: page, limit: limit)
        }
        let body: [String: Any]
        let items: [[String: Any]]
        if source == .netease {
            body = try await request("https://music.163.com/api/playlist/list", source: source,
                                     parameters: ["cat": category.providerID, "order": "hot", "limit": String(limit), "offset": String(page * limit)])
            guard let list = body["playlists"] as? [[String: Any]] else { throw MusicServiceError.invalidResponse }
            items = list
        } else if source == .qq {
            body = try await request("https://c.y.qq.com/splcloud/fcgi-bin/fcg_get_diss_by_tag.fcg", source: source,
                                     parameters: ["categoryId": category.providerID, "sortId": "5", "sin": String(page * limit), "ein": String(page * limit + limit - 1)])
            guard let data = body["data"] as? [String: Any], let list = data["list"] as? [[String: Any]] else { throw MusicServiceError.invalidResponse }
            items = list
        } else { throw MusicServiceError.sourceUnavailable }
        return items.compactMap { item in
            let creator = item["creator"] as? [String: Any] ?? [:]
            let id = (item["id"] as? NSNumber)?.stringValue ?? item["dissid"] as? String
            guard let id, let title = (item["name"] ?? item["dissname"]) as? String else { return nil }
            let artwork = (item["coverImgUrl"] ?? item["imgurl"]) as? String
            return MusicPlaylistSnapshot(source: source, externalID: id, title: title,
                subtitle: (creator["nickname"] ?? creator["name"]) as? String ?? category.title,
                artworkURL: artwork?.replacingOccurrences(of: "http://", with: "https://"),
                trackCount: item["trackCount"] as? Int ?? 0,
                ownerAccountID: (creator["userId"] as? NSNumber)?.stringValue ?? "", isEditable: false)
        }
    }

    private static func displayTitle(_ title: String) -> String {
        title.replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private func request(_ endpoint: String, source: CatalogSource, parameters: [String: String] = [:]) async throws -> [String: Any] {
        var components = URLComponents(string: endpoint)!
        var query = parameters
        if source == .qq {
            query.merge(["format": "json", "g_tk": "5381", "loginUin": "0", "hostUin": "0", "inCharset": "utf8", "outCharset": "utf-8", "platform": "yqq.json", "needNewCode": "0"]) { current, _ in current }
        }
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        request.setValue(source == .qq ? "https://y.qq.com/" : "https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await Self.sharedSession.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = body["code"] as? Int, code == (source == .qq ? 0 : 200) else { throw MusicServiceError.invalidResponse }
        return body
    }
}

protocol MusicPublicPlaylistSourceService: Sendable {
    func publicPlaylistTracks(id: String) async throws -> [MusicTrackSnapshot]
}

extension QQMusicService: MusicPublicPlaylistSourceService {
    func publicPlaylistTracks(id: String) async throws -> [MusicTrackSnapshot] {
        try await playlistTracks(id: id)
    }
}
