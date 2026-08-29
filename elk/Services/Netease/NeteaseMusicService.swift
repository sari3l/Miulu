import Foundation

/// Direct, source-isolated NetEase Web API client.
///
/// The URL session does not own a cookie store. The actor merges cookies from
/// every response. Only jars containing the authenticated MUSIC_U credential
/// are persisted, exclusively through the source-specific Keychain entry.
actor NeteaseMusicService: MusicSourceService {
    static let shared = NeteaseMusicService()

    nonisolated let source: CatalogSource = .netease
    nonisolated let supportedLoginMethods: [MusicLoginMethod] = [.serviceApp]

    private static let webOrigin = "https://music.163.com"
    private static let eapiOrigin = "https://interface.music.163.com"
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"

    private let session: URLSession
    private var cookieJar: [String: String] = [:]
    private var didLoadStoredSession = false
    private var sessionLoadTask: Task<[String: String], Error>?
    private var sessionRevision = 0
    private var activeLoginToken: String?

    init(session: URLSession? = nil) {
        let configuration = session?.configuration ?? URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        self.session = URLSession(configuration: configuration)
    }

    func restoreAccount() async -> MusicSourceAccount? {
        guard !Task.isCancelled else { return nil }
        do {
            try await loadStoredSessionIfNeeded()
            guard cookieJar["MUSIC_U"]?.isEmpty == false else { return nil }
            return try await fetchAccount()
        } catch {
            return nil
        }
    }

    func beginQRCodeLogin(method: MusicLoginMethod) async throws -> MusicLoginTicket {
        try Task.checkCancellation()
        guard method == .serviceApp else {
            throw MusicServiceError.requestFailed("网易云音乐仅支持使用网易云音乐 App 扫码")
        }
        sessionRevision &+= 1
        let loginRevision = sessionRevision
        activeLoginToken = nil
        try await loadStoredSessionIfNeeded()
        guard loginRevision == sessionRevision else { throw CancellationError() }

        let data = try await weapi(
            path: "/login/qrcode/unikey",
            payload: ["type": 1]
        )
        guard loginRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseQRKeyResponse = try await decodeBusinessResponse(data)
        guard !response.unikey.isEmpty else { throw MusicServiceError.invalidResponse }
        activeLoginToken = response.unikey

        let loginText = "\(Self.webOrigin)/login?codekey=\(response.unikey)"
        return MusicLoginTicket(
            source: .netease,
            method: .serviceApp,
            token: response.unikey,
            qrCode: .text(loginText)
        )
    }

    func pollQRCodeLogin(_ ticket: MusicLoginTicket) async throws -> MusicLoginState {
        try Task.checkCancellation()
        guard ticket.source == .netease,
              ticket.method == .serviceApp,
              !ticket.token.isEmpty else {
            throw MusicServiceError.requestFailed("这不是有效的网易云登录二维码")
        }
        guard activeLoginToken == ticket.token else { throw CancellationError() }
        let loginRevision = sessionRevision
        try await loadStoredSessionIfNeeded()
        guard loginRevision == sessionRevision, activeLoginToken == ticket.token else {
            throw CancellationError()
        }

        let data = try await weapi(
            path: "/login/qrcode/client/login",
            payload: ["key": ticket.token, "type": 1]
        )
        let response: NeteaseQRCheckResponse = try decode(data)
        guard loginRevision == sessionRevision, activeLoginToken == ticket.token else {
            throw CancellationError()
        }

        switch response.code {
        case 800:
            activeLoginToken = nil
            return .expired
        case 801:
            return .waiting
        case 802:
            return .scanned(nickname: response.nickname)
        case 803:
            if let rawCookie = response.cookie, !rawCookie.isEmpty {
                try await absorbCookieString(rawCookie)
            }
            guard loginRevision == sessionRevision, activeLoginToken == ticket.token else {
                throw CancellationError()
            }
            guard cookieJar["MUSIC_U"]?.isEmpty == false else {
                throw MusicServiceError.requestFailed("扫码成功，但网易云未返回登录凭证，请重新扫码")
            }
            guard let account = try await fetchAccount() else {
                throw MusicServiceError.requestFailed("登录成功，但未能读取网易云账号信息")
            }
            guard loginRevision == sessionRevision, activeLoginToken == ticket.token else {
                throw CancellationError()
            }
            activeLoginToken = nil
            return .authenticated(account)
        default:
            let detail = response.message?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MusicServiceError.requestFailed(
                detail?.isEmpty == false ? detail! : "网易云返回了未知的扫码状态（\(response.code)）"
            )
        }
    }

    func logout() async {
        try? await loadStoredSessionIfNeeded()
        activeLoginToken = nil
        sessionRevision &+= 1
        let logoutRevision = sessionRevision

        if !Task.isCancelled {
            if cookieJar["MUSIC_U"]?.isEmpty == false {
                _ = try? await weapi(path: "/logout", payload: [:])
            }
        }

        guard logoutRevision == sessionRevision else { return }
        cookieJar.removeAll(keepingCapacity: false)
        didLoadStoredSession = true
        sessionLoadTask = nil
        try? await KeychainSessionStore.shared.delete(for: .netease)
    }

    func search(_ query: String, limit: Int) async throws -> [CatalogSearchTrack] {
        try Task.checkCancellation()
        let keywords = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keywords.isEmpty else { return [] }
        try await loadStoredSessionForPublicRequest()

        let wasAuthenticated = hasAuthenticatedSession
        do {
            return try await performSearch(keywords, limit: limit)
        } catch MusicServiceError.loginExpired where wasAuthenticated {
            // Search is public. If a formerly valid account expired, retry the
            // current request once after dropping MUSIC_U instead of making the
            // user repeat the search.
            return try await performSearch(keywords, limit: limit)
        }
    }

    private func performSearch(_ keywords: String, limit: Int) async throws -> [CatalogSearchTrack] {
        let requestRevision = sessionRevision
        let wasAuthenticated = hasAuthenticatedSession
        let data = try await eapi(
            path: "/cloudsearch/pc",
            payload: [
                "s": keywords,
                "type": 1,
                "limit": min(max(limit, 1), 50),
                "offset": 0,
                "total": true,
            ]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseSearchResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: wasAuthenticated
        )
        return (response.result?.songs ?? []).map { song in
            CatalogSearchTrack(
                source: .netease,
                catalogID: String(song.id),
                playbackID: String(song.id),
                title: song.name,
                artists: song.artists.map(\.name).filter { !$0.isEmpty },
                album: song.album.name,
                pictureID: secureURLString(song.album.pictureURL),
                lyricID: String(song.id),
                duration: max(0, TimeInterval(song.durationMS) / 1_000)
            )
        }
    }

    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL {
        try Task.checkCancellation()
        guard request.source == .netease, Int64(request.playbackID) != nil else {
            throw MusicServiceError.streamUnavailable
        }
        try await loadStoredSessionForPublicRequest()

        let wasAuthenticated = hasAuthenticatedSession
        do {
            return try await requestAvailableStreamURL(id: request.playbackID)
        } catch MusicServiceError.loginExpired where wasAuthenticated {
            // Playback is also public for non-restricted tracks. Expire the
            // stale account, then retry the official channel anonymously once.
            return try await requestAvailableStreamURL(id: request.playbackID)
        }
    }

    private func requestAvailableStreamURL(id: String) async throws -> URL {
        // Authenticated requests carry MUSIC_U and therefore retain the user's
        // paid catalogue access. Anonymous requests use the same official API;
        // callers may fall back to UnlockService only when no official URL exists.
        // Prefer the desktop client's 192 kbps tier. Some catalogue entries only
        // expose the standard tier, so a missing URL is retried at 128 kbps.
        for level in ["higher", "standard"] {
            try Task.checkCancellation()
            if let url = try await requestStreamURL(id: id, level: level) {
                return url
            }
        }
        throw MusicServiceError.streamUnavailable
    }

    // MARK: - Account and playback

    private func fetchAccount() async throws -> MusicSourceAccount? {
        guard cookieJar["MUSIC_U"]?.isEmpty == false else { return nil }
        let requestRevision = sessionRevision
        let data = try await weapi(path: "/w/nuser/account/get", payload: [:])
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseAccountResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: true
        )
        guard let profile = response.profile else { return nil }
        return MusicSourceAccount(
            source: .netease,
            userID: String(profile.userID),
            nickname: profile.nickname,
            avatarURL: secureURLString(profile.avatarURL)
        )
    }

    private func requestStreamURL(id: String, level: String) async throws -> URL? {
        let requestRevision = sessionRevision
        let wasAuthenticated = hasAuthenticatedSession
        let data = try await eapi(
            path: "/song/enhance/player/url/v1",
            payload: [
                "ids": "[\(id)]",
                "level": level,
                "encodeType": "mp3",
            ]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteasePlaybackResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: wasAuthenticated,
            anonymousUnauthorizedError: .streamUnavailable
        )
        guard let value = response.data.first(where: { String($0.id) == id })?.url,
              let secureValue = secureURLString(value),
              let url = validatedPlaybackURL(secureValue)
        else { return nil }
        return url
    }

    private func validatedPlaybackURL(_ value: String) -> URL? {
        guard let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "music.126.net"
                || host.hasSuffix(".music.126.net")
                || host == "music.163.com"
                || host.hasSuffix(".music.163.com"),
              url.user == nil,
              url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        return url
    }

    // MARK: - Transport

    private func weapi(path: String, payload: [String: Any]) async throws -> Data {
        try Task.checkCancellation()
        var body = payload
        body["csrf_token"] = cookieJar["__csrf"] ?? ""
        let json = try serialize(body)
        let form = try NeteaseCrypto.makeWEAPIForm(json: json)

        var fullPath = path
        if let csrf = cookieJar["__csrf"], !csrf.isEmpty {
            let escaped = csrf.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? csrf
            fullPath += (fullPath.contains("?") ? "&" : "?") + "csrf_token=\(escaped)"
        }
        guard let url = URL(string: Self.webOrigin + "/weapi" + fullPath) else {
            throw MusicServiceError.invalidResponse
        }
        return try await post(url: url, form: form)
    }

    private func eapi(path: String, payload: [String: Any]) async throws -> Data {
        try Task.checkCancellation()
        let apiPath = "/api" + path
        var body = payload
        var header: [String: String] = [
            "os": "pc",
            "appver": "3.1.17",
            "osver": "Version 14.0",
            "deviceId": "elk-native-client",
            "requestId": String(Int.random(in: 20_000_000...29_999_999)),
            "clientSign": "",
            "versioncode": "140",
            "buildver": String(Int(Date().timeIntervalSince1970)),
            "resolution": "1920x1080",
            "channel": "",
        ]
        if let value = cookieJar["MUSIC_U"] { header["MUSIC_U"] = value }
        if let value = cookieJar["__csrf"] { header["__csrf"] = value }
        body["header"] = header

        let json = try serialize(body)
        let form = try NeteaseCrypto.makeEAPIForm(apiPath: apiPath, json: json)
        guard let url = URL(string: Self.eapiOrigin + "/eapi" + path) else {
            throw MusicServiceError.invalidResponse
        }
        return try await post(url: url, form: form)
    }

    private func post(url: URL, form: [String: String]) async throws -> Data {
        let requestRevision = sessionRevision
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.webOrigin, forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(cookieHeader(), forHTTPHeaderField: "Cookie")
        request.httpBody = encodeForm(form)

        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else {
                throw MusicServiceError.invalidResponse
            }
            if requestRevision == sessionRevision {
                try await absorbSetCookies(from: http, responseURL: url)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw MusicServiceError.requestFailed("网易云音乐请求失败（HTTP \(http.statusCode)）")
            }
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as MusicServiceError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost:
                throw MusicServiceError.requestFailed("无法连接网易云音乐，请检查网络后重试")
            case .timedOut:
                throw MusicServiceError.requestFailed("网易云音乐响应超时，请稍后重试")
            default:
                throw MusicServiceError.requestFailed("网易云音乐请求失败：\(error.localizedDescription)")
            }
        } catch {
            throw MusicServiceError.requestFailed("网易云音乐请求失败：\(error.localizedDescription)")
        }
    }

    private func cookieHeader() -> String {
        var values = cookieJar
        if values["os"] == nil { values["os"] = "pc" }
        if values["appver"] == nil { values["appver"] = "3.1.17" }
        return values.keys.sorted().map { "\($0)=\(values[$0]!)" }.joined(separator: "; ")
    }

    private func absorbSetCookies(from response: HTTPURLResponse, responseURL: URL) async throws {
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { fields, item in
            guard let name = item.key as? String else { return }
            fields[name] = String(describing: item.value)
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: responseURL)
        guard !cookies.isEmpty else { return }

        let now = Date()
        for cookie in cookies {
            if cookie.value.isEmpty || cookie.expiresDate.map({ $0 <= now }) == true {
                cookieJar.removeValue(forKey: cookie.name)
            } else {
                cookieJar[cookie.name] = cookie.value
            }
        }
        try await persistCookieJar()
    }

    private func absorbCookieString(_ rawValue: String) async throws {
        var changed = false
        for item in rawValue.components(separatedBy: ";;") {
            guard let pair = item.components(separatedBy: ";").first,
                  let separator = pair.firstIndex(of: "=")
            else { continue }
            let name = pair[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = pair[pair.index(after: separator)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            changed = true
            if value.isEmpty || value == "\"\"" {
                cookieJar.removeValue(forKey: name)
            } else {
                cookieJar[name] = value
            }
        }
        if changed { try await persistCookieJar() }
    }

    private func loadStoredSessionIfNeeded() async throws {
        try Task.checkCancellation()
        guard !didLoadStoredSession else { return }
        let revision = sessionRevision
        let task: Task<[String: String], Error>
        if let currentTask = sessionLoadTask {
            task = currentTask
        } else {
            let newTask = Task {
                try await KeychainSessionStore.shared.load(for: .netease) ?? [:]
            }
            sessionLoadTask = newTask
            task = newTask
        }

        do {
            let storedSession = try await task.value
            try Task.checkCancellation()
            if revision == sessionRevision, !didLoadStoredSession {
                cookieJar = storedSession
                didLoadStoredSession = true
                sessionLoadTask = nil
                if !hasAuthenticatedSession, !storedSession.isEmpty {
                    // Remove anonymous jars saved by older builds. They may stay
                    // in memory for this launch, but they are not account state.
                    try await KeychainSessionStore.shared.delete(for: .netease)
                }
            }
        } catch {
            if revision == sessionRevision {
                sessionLoadTask = nil
            }
            if error is CancellationError { throw CancellationError() }
            throw MusicServiceError.requestFailed("无法读取网易云登录信息：\(error.localizedDescription)")
        }
    }

    private func loadStoredSessionForPublicRequest() async throws {
        do {
            try await loadStoredSessionIfNeeded()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Search and playback are public capabilities. A Keychain read
            // failure may hide the optional account, but must not disable the
            // anonymous NetEase request path.
        }
    }

    private func persistCookieJar() async throws {
        do {
            // Anonymous API cookies are useful for the current process but do
            // not represent an account and must never become stored login data.
            if !hasAuthenticatedSession {
                try await KeychainSessionStore.shared.delete(for: .netease)
            } else {
                try await KeychainSessionStore.shared.save(cookieJar, for: .netease)
            }
        } catch {
            throw MusicServiceError.requestFailed("无法安全保存网易云登录信息：\(error.localizedDescription)")
        }
    }

    // MARK: - Decoding helpers

    private func serialize(_ value: [String: Any]) throws -> Data {
        do {
            return try JSONSerialization.data(withJSONObject: value)
        } catch {
            throw MusicServiceError.requestFailed("无法生成网易云请求数据")
        }
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw MusicServiceError.invalidResponse
        }
    }

    private func decodeBusinessResponse<T: Decodable>(
        _ data: Data,
        authenticatedRequest: Bool = false,
        anonymousUnauthorizedError: MusicServiceError? = nil
    ) async throws -> T {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let code = object["code"] as? Int,
           code != 200 {
            if code == 301 {
                // Anonymous API calls may also use 301 for an unavailable
                // operation. Only invalidate account state when this client
                // actually sent an authenticated NetEase session.
                if authenticatedRequest {
                    await expireSession()
                    throw MusicServiceError.loginExpired
                }
                if let anonymousUnauthorizedError {
                    throw anonymousUnauthorizedError
                }
            }
            let message = (object["message"] as? String) ?? (object["msg"] as? String)
            throw MusicServiceError.requestFailed(
                message?.isEmpty == false ? message! : "网易云接口返回错误（\(code)）"
            )
        }
        return try decode(data)
    }

    private func expireSession() async {
        cookieJar.removeAll(keepingCapacity: false)
        activeLoginToken = nil
        didLoadStoredSession = true
        sessionLoadTask = nil
        sessionRevision &+= 1
        try? await KeychainSessionStore.shared.delete(for: .netease)
        await MusicSessionEventBus.shared.sessionExpired(for: .netease)
    }

    private var hasAuthenticatedSession: Bool {
        cookieJar["MUSIC_U"]?.isEmpty == false
    }

    private func encodeForm(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let text = fields.keys.sorted().map { key in
            let value = fields[key] ?? ""
            return "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
        return Data(text.utf8)
    }

    private func secureURLString(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        if value.hasPrefix("http://") {
            return "https://" + value.dropFirst("http://".count)
        }
        return value
    }
}

// MARK: - NetEase response DTOs

nonisolated private struct NeteaseQRKeyResponse: Decodable {
    let unikey: String
}

nonisolated private struct NeteaseQRCheckResponse: Decodable {
    let code: Int
    let message: String?
    let nickname: String?
    let cookie: String?
}

nonisolated private struct NeteaseAccountResponse: Decodable {
    let profile: NeteaseProfile?
}

nonisolated private struct NeteaseProfile: Decodable {
    let userID: Int64
    let nickname: String
    let avatarURL: String?

    private enum CodingKeys: String, CodingKey {
        case userID = "userId"
        case nickname
        case avatarURL = "avatarUrl"
    }
}

nonisolated private struct NeteaseSearchResponse: Decodable {
    let result: NeteaseSearchResult?
}

nonisolated private struct NeteaseSearchResult: Decodable {
    let songs: [NeteaseSearchSong]?
}

nonisolated private struct NeteaseSearchSong: Decodable {
    let id: Int64
    let name: String
    let artists: [NeteaseSearchArtist]
    let album: NeteaseSearchAlbum
    let durationMS: Int64

    private enum CodingKeys: String, CodingKey {
        case id, name
        case artists = "ar"
        case album = "al"
        case durationMS = "dt"
    }
}

nonisolated private struct NeteaseSearchArtist: Decodable {
    let name: String
}

nonisolated private struct NeteaseSearchAlbum: Decodable {
    let name: String
    let pictureURL: String?

    private enum CodingKeys: String, CodingKey {
        case name
        case pictureURL = "picUrl"
    }
}

nonisolated private struct NeteasePlaybackResponse: Decodable {
    let data: [NeteasePlaybackItem]
}

nonisolated private struct NeteasePlaybackItem: Decodable {
    let id: Int64
    let url: String?
}
