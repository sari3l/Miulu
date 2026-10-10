import CryptoKit
import Foundation

/// Direct, source-isolated QQ Music Web API client.
///
/// QR-login cookies are kept only for the duration of the authorization
/// exchange. The source-specific Keychain item contains only the final QQ
/// Music credential returned by QQ Music's QQ/WeChat login exchange.
actor QQMusicService: MusicSourceService, MusicAccountPlaylistMutationService, MusicCategorizedSearchSourceService,
    MusicSearchSuggestionSourceService, MusicRadioService, MusicDiscoverySourceService, MusicAlbumDiscoverySourceService
{
    static let shared = QQMusicService()

    nonisolated let source: CatalogSource = .qq
    nonisolated let supportedLoginMethods: [MusicLoginMethod] = [.wechat, .qq]

    private static let musicUURL = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!
    private static let musicSURL = URL(string: "https://u.y.qq.com/cgi-bin/musics.fcg")!
    private static let smartBoxURL = URL(
        string: "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg"
    )!
    private static let musicSAESKeyHex = "bd305f10d0ff74b6ef54dab835b5e1cf"
    private static let musicSResponseXORKeyHex =
        "7a3f8c1d5e9b2f0a6c4d7e8b1f3a5c9d0e2b6f4a81"
    private static let loginExchangeURLs = [
        "https://u.y.qq.com/cgi-bin/musicu.fcg",
        "https://szu.y.qq.com/cgi-bin/musicu.fcg",
        "https://shu.y.qq.com/cgi-bin/musicu.fcg",
    ].compactMap { URL(string: $0) }
    private static let webOrigin = "https://y.qq.com"
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"

    private let session: URLSession
    private var credential: QQMusicCredential?
    private var didLoadStoredCredential = false
    private var credentialLoadTask: Task<[String: String]?, Error>?
    private var credentialRevision: UInt64 = 0
    private var needsAccountValidation = false
    private var authorizationGeneration = 0
    private var activeLoginToken: String?
    private var activeQQLoginCookies: [QQLoginCookie] = []
    private var activeQQLoginJSVersion = "20102616"
    private var activeQQLoginReferer = "https://xui.ptlogin2.qq.com/"

    init(session: URLSession? = nil) {
        let configuration = session?.configuration ?? URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: configuration)
    }

    func restoreAccount() async -> MusicSourceAccount? {
        guard !Task.isCancelled else { return nil }
        do {
            try await loadStoredCredentialIfNeeded()
            guard let current = validCredential else {
                needsAccountValidation = false
                return nil
            }
            let revision = credentialRevision
            let account = try await fetchAccount(
                using: current,
                invalidateOnExpired: true,
                expectedRevision: revision
            )
            guard revision == credentialRevision else { return nil }
            needsAccountValidation = false
            return account
        } catch {
            return nil
        }
    }

    func beginQRCodeLogin(method: MusicLoginMethod) async throws -> MusicLoginTicket {
        try Task.checkCancellation()
        authorizationGeneration &+= 1
        let generation = authorizationGeneration
        activeLoginToken = nil
        activeQQLoginCookies = []
        activeQQLoginJSVersion = "20102616"
        activeQQLoginReferer = "https://xui.ptlogin2.qq.com/"

        switch method {
        case .qq:
            return try await beginQQQRCodeLogin(generation: generation)
        case .wechat:
            return try await beginWeChatQRCodeLogin(generation: generation)
        case .serviceApp:
            throw MusicServiceError.requestFailed("QQ 音乐不支持这种扫码方式")
        }
    }

    private func beginQQQRCodeLogin(generation: Int) async throws -> MusicLoginTicket {
        let loginJumpURL = "https://graph.qq.com/oauth2.0/login_jump"
        let xloginURL = try makeURL(
            "https://xui.ptlogin2.qq.com/cgi-bin/xlogin",
            query: [
                "appid": "716027609",
                "daid": "383",
                "style": "33",
                "login_text": "登录",
                "hide_title_bar": "1",
                "hide_border": "1",
                "target": "self",
                "s_url": loginJumpURL,
                "pt_3rd_aid": "100497308",
                "theme": "2",
            ]
        )
        activeQQLoginReferer = xloginURL.absoluteString
        var xloginRequest = URLRequest(url: xloginURL)
        xloginRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        xloginRequest.setValue("https://graph.qq.com/", forHTTPHeaderField: "Referer")

        let (xloginData, xloginResponse) = try await perform(xloginRequest)
        try ensureActiveGeneration(generation)
        guard (200..<300).contains(xloginResponse.statusCode),
              let xloginPage = String(data: xloginData, encoding: .utf8) else {
            throw MusicServiceError.requestFailed(
                "QQ 登录会话初始化失败（HTTP \(xloginResponse.statusCode)）"
            )
        }
        mergeActiveQQLoginCookies(responseCookieObjects(xloginResponse, for: xloginURL))
        activeQQLoginJSVersion = firstRegexCapture(
            in: xloginPage,
            pattern: #"ptui_version:encodeURIComponent\(\"(\d+)\"\)"#
        ) ?? activeQQLoginJSVersion

        let url = try makeURL(
            "https://xui.ptlogin2.qq.com/ssl/ptqrshow",
            query: [
                "appid": "716027609",
                "e": "2",
                "l": "M",
                "s": "3",
                "d": "72",
                "v": "4",
                "t": String(Double.random(in: 0..<1)),
                "daid": "383",
                "pt_3rd_aid": "100497308",
                "u1": loginJumpURL,
            ]
        )
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(xloginURL.absoluteString, forHTTPHeaderField: "Referer")
        setActiveQQLoginCookies(on: &request)

        let (data, response) = try await perform(request)
        try ensureActiveGeneration(generation)
        guard (200..<300).contains(response.statusCode), !data.isEmpty else {
            throw MusicServiceError.requestFailed("QQ 音乐登录二维码加载失败（HTTP \(response.statusCode)）")
        }
        mergeActiveQQLoginCookies(responseCookieObjects(response, for: url))
        guard let qrsig = activeQQLoginCookieValue(named: "qrsig"), !qrsig.isEmpty else {
            throw MusicServiceError.requestFailed("QQ 音乐未返回二维码登录标识，请重试")
        }
        try ensureActiveGeneration(generation)
        activeLoginToken = qrsig
        return MusicLoginTicket(source: .qq, method: .qq, token: qrsig, qrCode: .imageData(data))
    }

    private func beginWeChatQRCodeLogin(generation: Int) async throws -> MusicLoginTicket {
        activeQQLoginCookies = []
        let oauthState = UUID().uuidString.lowercased()
        let connectURL = try makeURL(
            "https://open.weixin.qq.com/connect/qrconnect",
            query: [
                "appid": "wx48db31d50e334801",
                "redirect_uri": "https://y.qq.com/portal/wx_redirect.html?login_type=2&surl=https://y.qq.com/",
                "response_type": "code",
                "scope": "snsapi_login",
                "state": oauthState,
                "href": "https://y.qq.com/mediastyle/music_v17/src/css/popup_wechat.css#wechat_redirect",
            ]
        )
        var connectRequest = URLRequest(url: connectURL)
        connectRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let (pageData, pageResponse) = try await perform(connectRequest)
        try ensureActiveGeneration(generation)
        guard (200..<300).contains(pageResponse.statusCode),
              let page = String(data: pageData, encoding: .utf8),
              let uuid = parseWeChatUUID(page),
              uuid.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else {
            throw MusicServiceError.requestFailed("微信登录二维码标识获取失败，请重试")
        }

        let imageURL = URL(string: "https://open.weixin.qq.com/connect/qrcode/")!
            .appendingPathComponent(uuid)
        var imageRequest = URLRequest(url: imageURL)
        imageRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        imageRequest.setValue(
            "https://open.weixin.qq.com/connect/qrconnect",
            forHTTPHeaderField: "Referer"
        )
        let (imageData, imageResponse) = try await perform(imageRequest)
        try ensureActiveGeneration(generation)
        guard (200..<300).contains(imageResponse.statusCode), !imageData.isEmpty else {
            throw MusicServiceError.requestFailed("微信登录二维码加载失败（HTTP \(imageResponse.statusCode)）")
        }

        activeLoginToken = uuid
        return MusicLoginTicket(source: .qq, method: .wechat, token: uuid, qrCode: .imageData(imageData))
    }

    func pollQRCodeLogin(_ ticket: MusicLoginTicket) async throws -> MusicLoginState {
        try Task.checkCancellation()
        guard ticket.source == .qq,
              supportedLoginMethods.contains(ticket.method),
              !ticket.token.isEmpty else {
            throw MusicServiceError.requestFailed("这不是有效的 QQ 音乐登录二维码")
        }
        guard activeLoginToken == ticket.token else { throw CancellationError() }
        let generation = authorizationGeneration

        switch ticket.method {
        case .qq:
            return try await pollQQQRCodeLogin(ticket, generation: generation)
        case .wechat:
            return try await pollWeChatQRCodeLogin(ticket, generation: generation)
        case .serviceApp:
            throw MusicServiceError.requestFailed("QQ 音乐不支持这种扫码方式")
        }
    }

    private func pollQQQRCodeLogin(
        _ ticket: MusicLoginTicket,
        generation: Int
    ) async throws -> MusicLoginState {

        var pollQuery = [
            "u1": "https://graph.qq.com/oauth2.0/login_jump",
            "ptqrtoken": String(hash33(ticket.token, seed: 0) & 0x7fff_ffff),
            "ptredirect": "0",
            "h": "1",
            "t": "1",
            "g": "1",
            "from_ui": "1",
            "ptlang": "2052",
            "action": "0-0-\(Int64(Date().timeIntervalSince1970 * 1_000))",
            "js_ver": activeQQLoginJSVersion,
            "js_type": "1",
            "pt_uistyle": "40",
            "aid": "716027609",
            "daid": "383",
            "pt_3rd_aid": "100497308",
            "has_onekey": "1",
        ]
        if let loginSignature = activeQQLoginCookieValue(named: "pt_login_sig") {
            pollQuery["login_sig"] = loginSignature
        }
        let url = try makeURL(
            "https://xui.ptlogin2.qq.com/ssl/ptqrlogin",
            query: pollQuery
        )
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(activeQQLoginReferer, forHTTPHeaderField: "Referer")
        setActiveQQLoginCookies(on: &request)

        let (data, response) = try await perform(request)
        try ensureActiveLogin(token: ticket.token, generation: generation)
        mergeActiveQQLoginCookies(responseCookieObjects(response, for: url))
        guard (200..<300).contains(response.statusCode),
              let text = String(data: data, encoding: .utf8),
              let arguments = parsePTUICallback(text),
              let status = Int(arguments.first ?? "")
        else { throw MusicServiceError.invalidResponse }

        switch status {
        case 66:
            return .waiting
        case 67:
            return .scanned(nickname: nil)
        case 65:
            activeLoginToken = nil
            activeQQLoginCookies = []
            return .expired
        case 68:
            activeLoginToken = nil
            activeQQLoginCookies = []
            throw MusicServiceError.requestFailed("已拒绝 QQ 音乐登录，请重新扫码")
        case 0:
            guard arguments.count >= 3, let callbackURL = URL(string: arguments[2]) else {
                throw MusicServiceError.requestFailed("QQ 扫码成功，但没有返回授权地址")
            }
            guard isValidQQCheckSignatureURL(callbackURL) else {
                throw MusicServiceError.requestFailed("QQ 扫码成功，但授权地址不受信任")
            }
            let callbackParameters = queryItems(callbackURL)
            guard let uin = callbackParameters["uin"], !uin.isEmpty,
                  let sigx = callbackParameters["ptsigx"], !sigx.isEmpty else {
                throw MusicServiceError.requestFailed("QQ 扫码成功，但授权参数不完整")
            }

            return try await finishQQAuthorization(
                callbackURL: callbackURL,
                loginToken: ticket.token,
                generation: generation
            )
        default:
            let message = arguments.count > 4 ? arguments[4] : nil
            throw MusicServiceError.requestFailed(
                message?.isEmpty == false ? message! : "QQ 返回了未知的扫码状态（\(status)）"
            )
        }
    }

    private func pollWeChatQRCodeLogin(
        _ ticket: MusicLoginTicket,
        generation: Int
    ) async throws -> MusicLoginState {
        let url = try makeURL(
            "https://lp.open.weixin.qq.com/connect/l/qrconnect",
            query: [
                "uuid": ticket.token,
                "_": String(Int64(Date().timeIntervalSince1970 * 1_000)),
            ]
        )
        var request = URLRequest(url: url)
        request.timeoutInterval = 35
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://open.weixin.qq.com/", forHTTPHeaderField: "Referer")

        let (data, response) = try await perform(request)
        try ensureActiveLogin(token: ticket.token, generation: generation)
        guard (200..<300).contains(response.statusCode),
              let text = String(data: data, encoding: .utf8),
              let status = parseWeChatStatus(text) else {
            throw MusicServiceError.invalidResponse
        }

        switch status.code {
        case 408:
            return .waiting
        case 404:
            return .scanned(nickname: nil)
        case 405:
            guard let authorizationCode = status.authorizationCode,
                  !authorizationCode.isEmpty else {
                throw MusicServiceError.requestFailed("微信扫码成功，但没有返回授权 code")
            }
            return try await finishWeChatAuthorization(
                code: authorizationCode,
                loginToken: ticket.token,
                generation: generation
            )
        case 402:
            activeLoginToken = nil
            return .expired
        case 403:
            activeLoginToken = nil
            throw MusicServiceError.requestFailed("已拒绝微信登录，请重新扫码")
        default:
            throw MusicServiceError.requestFailed("微信返回了未知的扫码状态（\(status.code)）")
        }
    }

    func logout() async {
        try? await logout(scope: .thisDevice)
    }

    func logout(scope: MusicAccountLogoutScope) async throws {
        authorizationGeneration &+= 1
        activeLoginToken = nil
        activeQQLoginCookies = []
        credentialRevision &+= 1
        let logoutRevision = credentialRevision
        try await KeychainSessionStore.shared.signOut(
            for: .qq, everywhere: scope == .allDevices, mutationRevision: logoutRevision
        )
        guard credentialRevision == logoutRevision else { throw CancellationError() }
        credential = nil
        didLoadStoredCredential = true
        credentialLoadTask = nil
    }

    func reloadStoredSession() async throws -> Bool {
        let previousRevision = credentialRevision
        let needsReload = try await KeychainSessionStore.shared.needsReconciliation(
            for: .qq, currentSession: credential?.storedValues
        )
        guard credentialRevision == previousRevision else { throw CancellationError() }
        guard needsReload else { return needsAccountValidation }
        credentialRevision &+= 1
        let revision = credentialRevision
        let stored = try await KeychainSessionStore.shared.load(for: .qq, mutationRevision: revision)
        guard credentialRevision == revision else { throw CancellationError() }
        let incoming = stored.flatMap(QQMusicCredential.init(stored:))
        let changed = incoming?.storedValues != credential?.storedValues
        needsAccountValidation = needsAccountValidation || changed
        credential = incoming
        didLoadStoredCredential = true
        credentialLoadTask = nil
        return needsAccountValidation
    }

    func search(
        _ query: String,
        page: Int,
        limit: Int
    ) async throws -> [MusicTrackSnapshot] {
        try Task.checkCancellation()
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return [] }
        let requestedPage = max(page, 1)
        let snapshot = try await optionalCredentialSnapshot()

        do {
            return try await search(
                keyword,
                page: requestedPage,
                limit: limit,
                snapshot: snapshot
            )
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            return try await search(
                keyword,
                page: requestedPage,
                limit: limit,
                snapshot: credentialSnapshot(credential: nil)
            )
        }
    }

    func searchSuggestions(
        _ query: String,
        limit: Int
    ) async throws -> [MusicSearchSuggestion] {
        try Task.checkCancellation()
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty,
              var components = URLComponents(
                url: Self.smartBoxURL,
                resolvingAgainstBaseURL: false
              )
        else {
            return []
        }
        components.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "key", value: keyword),
            URLQueryItem(name: "inCharset", value: "utf8"),
            URLQueryItem(name: "outCharset", value: "utf-8"),
            URLQueryItem(name: "platform", value: "yqq"),
        ]
        guard let url = components.url,
              url.scheme == "https",
              url.host == "c.y.qq.com" else {
            throw MusicServiceError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.webOrigin + "/", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await perform(request)
        guard (200..<300).contains(response.statusCode),
              response.url?.scheme == "https",
              response.url?.host == "c.y.qq.com",
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = dictionary(object),
              (int(root["code"]) ?? 0) == 0,
              let result = dictionary(root["data"])
        else {
            throw MusicServiceError.invalidResponse
        }

        var suggestions: [MusicSearchSuggestion] = []
        suggestions.append(contentsOf: smartBoxSuggestions(
            in: result,
            category: "singer",
            kind: .artist
        ))
        suggestions.append(contentsOf: smartBoxSuggestions(
            in: result,
            category: "album",
            kind: .album
        ))
        suggestions.append(contentsOf: smartBoxSuggestions(
            in: result,
            category: "song",
            kind: .track
        ))
        suggestions.append(contentsOf: smartBoxSuggestions(
            in: result,
            category: "mv",
            kind: .musicVideo
        ))
        return MusicSearchSuggestion.limited(suggestions, to: limit)
    }

    private func smartBoxSuggestions(
        in response: [String: Any],
        category: String,
        kind: MusicSearchSuggestion.Kind
    ) -> [MusicSearchSuggestion] {
        guard let container = dictionary(response[category]),
              let values = array(container["itemlist"]) else {
            return []
        }
        return values.compactMap { value in
            guard let item = dictionary(value) else { return nil }
            let title = cleanText(string(item["name"]) ?? "")
            let mediaMID = firstNonEmptyString(item["mid"])
            let musicVideoID = firstNonEmptyString(item["vid"])
            let providerID = kind == .musicVideo
                ? firstNonEmptyString(
                    item["vid"],
                    item["mid"],
                    item["id"],
                    item["docid"]
                )
                : firstNonEmptyString(item["mid"], item["id"], item["docid"])
            guard !title.isEmpty, let providerID else { return nil }
            let artist = cleanText(string(item["singer"]) ?? "")
            let detail = kind == .artist || artist == title || artist.isEmpty
                ? nil
                : artist
            return MusicSearchSuggestion(
                source: .qq,
                providerID: providerID,
                query: title,
                detail: detail,
                kind: kind,
                artworkReference: secureURLString(string(item["pic"]))
                    ?? (kind == .musicVideo
                        ? qqMusicVideoArtworkURL(
                            for: mediaMID,
                            videoID: musicVideoID
                        )
                        : nil),
                artworkSeed: providerID
            )
        }
    }

    func categorizedSearch(
        _ query: String,
        page: Int,
        limit: Int
    ) async throws -> MusicCategorizedSearchResults {
        try Task.checkCancellation()
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            return MusicCategorizedSearchResults(
                tracks: [],
                artists: [],
                albums: [],
                trackHasMore: false,
                artistHasMore: false,
                albumHasMore: false
            )
        }
        let requestedPage = max(page, 1)
        let snapshot = try await optionalCredentialSnapshot()

        do {
            return try await categorizedSearch(
                keyword,
                page: requestedPage,
                limit: limit,
                snapshot: snapshot
            )
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            return try await categorizedSearch(
                keyword,
                page: requestedPage,
                limit: limit,
                snapshot: credentialSnapshot(credential: nil)
            )
        } catch is CancellationError where !Task.isCancelled
            && snapshot.credential != nil
            && credentialRevision != snapshot.revision {
            // A concurrently running category request may invalidate the
            // shared credential while another request is still in flight.
            // Treat that internal stale-revision cancellation the same as
            // `search` treats an explicit login-expired response.
            return try await categorizedSearch(
                keyword,
                page: requestedPage,
                limit: limit,
                snapshot: credentialSnapshot(credential: nil)
            )
        }
    }

    private func categorizedSearch(
        _ keyword: String,
        page: Int,
        limit: Int,
        snapshot: QQCredentialSnapshot
    ) async throws -> MusicCategorizedSearchResults {
        let pageSize = min(max(limit, 1), 50)

        async let tracks = search(
            keyword,
            page: page,
            limit: pageSize,
            snapshot: snapshot
        )
        async let artists = optionalSearchArtists(
            keyword,
            page: page,
            limit: pageSize,
            snapshot: snapshot
        )
        async let albums = optionalSearchAlbums(
            keyword,
            page: page,
            limit: pageSize,
            snapshot: snapshot
        )

        let results = try await (tracks, artists, albums)
        return MusicCategorizedSearchResults(
            tracks: results.0,
            artists: results.1,
            albums: results.2,
            trackHasMore: results.0.count >= pageSize,
            artistHasMore: results.1.map { $0.count >= pageSize },
            albumHasMore: results.2.map { $0.count >= pageSize }
        )
    }

    private func search(
        _ keyword: String,
        page: Int,
        limit: Int,
        snapshot: QQCredentialSnapshot
    ) async throws -> [MusicTrackSnapshot] {
        let current = snapshot.credential
        let envelope = try await postMusicU(
            requestKey: "music.search.SearchCgiService",
            module: "music.search.SearchCgiService",
            method: "DoSearchForQQMusicDesktop",
            parameter: [
                "search_type": 0,
                "query": keyword,
                "page_num": page,
                "num_per_page": min(max(limit, 1), 50),
            ],
            credential: current,
            common: nil,
            credentialRevision: snapshot.authenticatedRevision
        )

        let data = dictionary(envelope["data"]) ?? [:]
        let body = dictionary(data["body"]) ?? [:]
        let songContainer = dictionary(body["song"]) ?? [:]
        let rawSongs = array(songContainer["list"])
            ?? array(body["item_song"])
            ?? []
        let results = mapSearchTracks(rawSongs)
        CatalogResponseDiagnostics.mappedSearch(
            source: .qq,
            page: page,
            tracks: results
        )
        return results
    }

    private func mapSearchTracks(_ rawSongs: [Any]) -> [MusicTrackSnapshot] {
        rawSongs.compactMap { value -> MusicTrackSnapshot? in
            guard let container = dictionary(value) else { return nil }
            let song = dictionary(container["songInfo"]) ?? container
            let mid = firstNonEmptyString(song["mid"], song["songmid"], song["song_mid"])
            let title = cleanText(
                string(song["title"])
                    ?? string(song["name"])
                    ?? string(song["songname"])
                    ?? ""
            )
            guard let mid, !mid.isEmpty, !title.isEmpty else { return nil }

            let singerSnapshots: [MusicArtistSnapshot] = (array(song["singer"]) ?? array(song["singers"]) ?? []).compactMap { value -> MusicArtistSnapshot? in
                guard let singer = dictionary(value) else { return nil }
                let name = cleanText(string(singer["name"]) ?? string(singer["title"]) ?? "")
                guard !name.isEmpty else { return nil }
                let singerMID = firstNonEmptyString(
                    singer["mid"],
                    singer["singer_mid"],
                    singer["singermid"]
                )
                let providerID = singerMID ?? firstNonEmptyString(
                    singer["id"],
                    singer["singer_id"]
                )
                    ?? displayFallbackProviderID(name)
                return MusicArtistSnapshot(
                    source: .qq,
                    providerID: providerID,
                    name: name,
                    artworkURL: qqArtistArtworkURL(for: singerMID)
                )
            }
            let album = dictionary(song["album"]) ?? [:]
            let albumName = cleanText(
                string(album["name"])
                    ?? string(album["title"])
                    ?? string(song["albumname"])
                    ?? ""
            )
            let albumMID = firstNonEmptyString(
                album["mid"], album["pmid"], song["albummid"]
            )
            let albumProviderID = albumMID
                ?? firstNonEmptyString(album["id"], song["albumid"])
            let artwork = albumMID.flatMap { value -> String? in
                guard !value.isEmpty else { return nil }
                return "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(value).jpg?max_age=2592000"
            }
            let duration = max(0, double(song["interval"]) ?? double(song["duration"]) ?? 0)
            let catalogID = firstNonEmptyString(song["id"], song["songid"])
                ?? mid
            let albumSnapshot = albumName.isEmpty ? nil : MusicAlbumSnapshot(
                source: .qq,
                providerID: albumProviderID ?? displayFallbackProviderID(
                    "\(albumName):\(singerSnapshots.map(\.providerID).joined(separator: ":"))"
                ),
                title: albumName,
                artists: singerSnapshots,
                artworkURL: artwork
            )

            return MusicTrackSnapshot(
                source: .qq,
                catalogID: catalogID,
                playbackID: mid,
                providerType: int(song["type"]) ?? int(song["songtype"]),
                title: title,
                artists: singerSnapshots.map(\.name),
                album: albumName,
                pictureID: artwork,
                lyricID: mid,
                duration: duration,
                artistSnapshots: singerSnapshots,
                albumSnapshot: albumSnapshot
            )
        }
    }

    private func optionalSearchArtists(
        _ keyword: String,
        page: Int,
        limit: Int,
        snapshot: QQCredentialSnapshot
    ) async throws -> [MusicArtistSnapshot]? {
        do {
            let rawArtists = try await searchCategoryList(
                keyword,
                page: page,
                limit: limit,
                searchType: 1,
                categoryKey: "singer",
                fallbackKeys: ["item_singer"],
                snapshot: snapshot
            )
            return rawArtists.compactMap(mapSearchArtist)
        } catch is CancellationError {
            throw CancellationError()
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            throw MusicServiceError.loginExpired
        } catch {
            return nil
        }
    }

    private func optionalSearchAlbums(
        _ keyword: String,
        page: Int,
        limit: Int,
        snapshot: QQCredentialSnapshot
    ) async throws -> [MusicAlbumSnapshot]? {
        do {
            let rawAlbums = try await searchCategoryList(
                keyword,
                page: page,
                limit: limit,
                searchType: 2,
                categoryKey: "album",
                fallbackKeys: ["item_album"],
                snapshot: snapshot
            )
            return rawAlbums.compactMap(mapSearchAlbum)
        } catch is CancellationError {
            throw CancellationError()
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            throw MusicServiceError.loginExpired
        } catch {
            return nil
        }
    }

    private func searchCategoryList(
        _ keyword: String,
        page: Int,
        limit: Int,
        searchType: Int,
        categoryKey: String,
        fallbackKeys: [String],
        snapshot: QQCredentialSnapshot
    ) async throws -> [Any] {
        let envelope = try await postMusicU(
            requestKey: "music.search.SearchCgiService",
            module: "music.search.SearchCgiService",
            method: "DoSearchForQQMusicDesktop",
            parameter: [
                "search_type": searchType,
                "query": keyword,
                "page_num": page,
                "num_per_page": min(max(limit, 1), 50),
            ],
            credential: snapshot.credential,
            common: nil,
            credentialRevision: snapshot.authenticatedRevision
        )

        guard let data = dictionary(envelope["data"]),
              let body = dictionary(data["body"]) else {
            throw MusicServiceError.invalidResponse
        }
        if let container = dictionary(body[categoryKey]),
           let list = array(container["list"]) {
            return list
        }
        for key in fallbackKeys {
            if let list = array(body[key]) { return list }
        }
        throw MusicServiceError.invalidResponse
    }

    private func mapSearchArtist(_ value: Any) -> MusicArtistSnapshot? {
        guard let container = dictionary(value) else { return nil }
        let artist = dictionary(container["singerInfo"])
            ?? dictionary(container["singer"])
            ?? container
        let name = cleanText(
            string(artist["singerName"])
                ?? string(artist["name"])
                ?? string(artist["title"])
                ?? ""
        )
        let singerMID = firstNonEmptyString(
            artist["singerMID"],
            artist["singerMid"],
            artist["mid"],
            artist["singer_mid"],
            artist["singermid"]
        )
        let numericID = firstNonEmptyString(
            artist["singerID"],
            artist["singerId"],
            artist["id"],
            artist["singer_id"]
        ).flatMap { $0 == "0" ? nil : $0 }
        guard !name.isEmpty,
              let providerID = singerMID.flatMap({ $0 == "0" ? nil : $0 }) ?? numericID else {
            return nil
        }
        let artwork = secureURLString(firstNonEmptyString(
            artist["singerPic"],
            artist["pic"],
            artist["picUrl"],
            artist["avatar"]
        )) ?? qqArtistArtworkURL(for: singerMID)
        return MusicArtistSnapshot(
            source: .qq,
            providerID: providerID,
            name: name,
            artworkURL: artwork
        )
    }

    private func mapSearchAlbum(_ value: Any) -> MusicAlbumSnapshot? {
        guard let container = dictionary(value) else { return nil }
        let album = dictionary(container["albumInfo"])
            ?? dictionary(container["album"])
            ?? container
        let title = cleanText(
            string(album["albumName"])
                ?? string(album["name"])
                ?? string(album["title"])
                ?? ""
        )
        let albumMID = firstNonEmptyString(
            album["albumMID"],
            album["albumMid"],
            album["mid"]
        )
        let numericID = firstNonEmptyString(
            album["albumID"],
            album["albumId"],
            album["id"]
        ).flatMap { $0 == "0" ? nil : $0 }
        guard !title.isEmpty,
              let providerID = albumMID.flatMap({ $0 == "0" ? nil : $0 }) ?? numericID else {
            return nil
        }

        let rawArtists = array(album["singer_list"])
            ?? array(album["singerList"])
            ?? array(album["singers"])
        var artists = rawArtists?.compactMap(mapSearchArtist) ?? []
        if artists.isEmpty, let artist = mapSearchArtist(album) {
            artists = [artist]
        }
        let artwork = secureURLString(firstNonEmptyString(
            album["albumPic"],
            album["pic"],
            album["picUrl"]
        )) ?? albumMID.map {
            "https://y.gtimg.cn/music/photo_new/T002R300x300M000\($0).jpg?max_age=2592000"
        }
        return MusicAlbumSnapshot(
            source: .qq,
            providerID: providerID,
            title: title,
            artists: artists,
            artworkURL: artwork,
            releaseDate: Self.albumReleaseDate(string(album["release_time"]))
        )
    }

    // MARK: - Catalog details

    func albumTracks(
        id: String,
        page: Int,
        limit: Int
    ) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        try Task.checkCancellation()
        let albumID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !albumID.isEmpty else { throw MusicServiceError.sourceUnavailable }
        let requestedPage = max(page, 1)
        let pageSize = min(max(limit, 1), 50)
        let snapshot = try await optionalCredentialSnapshot()

        do {
            return try await albumTracks(
                id: albumID,
                page: requestedPage,
                pageSize: pageSize,
                snapshot: snapshot
            )
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            return try await albumTracks(
                id: albumID,
                page: requestedPage,
                pageSize: pageSize,
                snapshot: credentialSnapshot(credential: nil)
            )
        }
    }

    private func albumTracks(
        id albumID: String,
        page: Int,
        pageSize: Int,
        snapshot: QQCredentialSnapshot
    ) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        let current = snapshot.credential
        let begin = try pageOffset(page: page, pageSize: pageSize)
        let numericAlbumID = Int(albumID)
        let envelope = try await postMusicU(
            requestKey: "req_0",
            module: "music.musichallAlbum.AlbumSongList",
            method: "GetAlbumSongList",
            parameter: [
                "albumMid": numericAlbumID == nil ? albumID : "",
                "albumID": numericAlbumID ?? 0,
                "begin": begin,
                "num": pageSize,
                "order": 2,
            ],
            credential: current,
            common: webCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )
        let payload = dictionary(envelope["data"]) ?? envelope
        guard let rawSongs = array(payload["songList"]) else {
            throw MusicServiceError.invalidResponse
        }
        let tracks = mapSearchTracks(rawSongs)
        let totalCount = int(payload["totalNum"])
        let hasMore = catalogHasMore(
            begin: begin,
            returnedCount: rawSongs.count,
            totalCount: totalCount,
            pageSize: pageSize
        )
        return MusicCatalogPage(
            items: tracks,
            page: page,
            pageSize: pageSize,
            totalCount: totalCount,
            hasMore: hasMore
        )
    }

    func artistContent(
        id: String,
        page: Int,
        limit: Int
    ) async throws -> MusicArtistContent {
        try Task.checkCancellation()
        let artistID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artistID.isEmpty else { throw MusicServiceError.sourceUnavailable }
        let requestedPage = max(page, 1)
        let pageSize = min(max(limit, 1), 50)
        let snapshot = try await optionalCredentialSnapshot()

        do {
            return try await artistContent(
                id: artistID,
                page: requestedPage,
                pageSize: pageSize,
                snapshot: snapshot
            )
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            return try await artistContent(
                id: artistID,
                page: requestedPage,
                pageSize: pageSize,
                snapshot: credentialSnapshot(credential: nil)
            )
        }
    }

    func artistTracks(id: String, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        try Task.checkCancellation()
        let artistID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artistID.isEmpty else { throw MusicServiceError.sourceUnavailable }
        let snapshot = try await optionalCredentialSnapshot()
        do {
            return try await artistTracks(id: artistID, page: max(page, 1), pageSize: min(max(limit, 1), 50), snapshot: snapshot)
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            return try await artistTracks(id: artistID, page: max(page, 1), pageSize: min(max(limit, 1), 50),
                                          snapshot: credentialSnapshot(credential: nil))
        }
    }

    private func artistTracks(
        id artistID: String, page: Int, pageSize: Int, snapshot: QQCredentialSnapshot
    ) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        let begin = try pageOffset(page: page, pageSize: pageSize)
        let envelope = try await postMusicU(
            requestKey: "songs",
            module: "musichall.song_list_server",
            method: "GetSingerSongList",
            parameter: ["singerMid": artistID, "order": 1, "begin": begin, "num": pageSize],
            credential: snapshot.credential,
            common: webCommon(credential: snapshot.credential),
            credentialRevision: snapshot.authenticatedRevision
        )
        let payload = dictionary(envelope["data"]) ?? envelope
        guard let rawTracks = array(payload["songList"]) else { throw MusicServiceError.invalidResponse }
        let total = int(payload["totalNum"])
        return MusicCatalogPage(
            items: mapSearchTracks(rawTracks), page: page, pageSize: pageSize, totalCount: total,
            hasMore: catalogHasMore(begin: begin, returnedCount: rawTracks.count, totalCount: total, pageSize: pageSize)
        )
    }

    private func artistContent(
        id artistID: String,
        page: Int,
        pageSize: Int,
        snapshot: QQCredentialSnapshot
    ) async throws -> MusicArtistContent {
        let current = snapshot.credential
        let begin = try pageOffset(page: page, pageSize: pageSize)
        let tracks = try await artistTracks(id: artistID, page: page, pageSize: pageSize, snapshot: snapshot)
        try Task.checkCancellation()
        let albumsEnvelope = try await postMusicU(
            requestKey: "albums",
            module: "music.musichallAlbum.AlbumListServer",
            method: "GetAlbumList",
            parameter: [
                "singerMid": artistID,
                "order": 0,
                "begin": begin,
                "num": pageSize,
                "songNumTag": 0,
                "singerID": 0,
            ],
            credential: current,
            common: webCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )

        let albumPayload = dictionary(albumsEnvelope["data"]) ?? albumsEnvelope
        guard let rawAlbums = array(albumPayload["albumList"]) else {
            throw MusicServiceError.invalidResponse
        }

        let albums = mapArtistAlbums(rawAlbums, artistID: artistID)
        let albumTotal = int(albumPayload["total"])
        return MusicArtistContent(
            tracks: tracks,
            albums: MusicCatalogPage(
                items: albums,
                page: page,
                pageSize: pageSize,
                totalCount: albumTotal,
                hasMore: catalogHasMore(
                    begin: begin,
                    returnedCount: rawAlbums.count,
                    totalCount: albumTotal,
                    pageSize: pageSize
                )
            )
        )
    }

    private func pageOffset(page: Int, pageSize: Int) throws -> Int {
        let (offset, overflow) = (page - 1).multipliedReportingOverflow(by: pageSize)
        guard !overflow else {
            throw MusicServiceError.requestFailed("分页参数过大")
        }
        return offset
    }

    private func catalogHasMore(
        begin: Int,
        returnedCount: Int,
        totalCount: Int?,
        pageSize: Int
    ) -> Bool {
        guard let totalCount else { return returnedCount == pageSize }
        guard begin < totalCount else { return false }
        return returnedCount < totalCount - begin
    }

    private func mapArtistAlbums(
        _ rawAlbums: [Any],
        artistID: String
    ) -> [MusicAlbumSnapshot] {
        rawAlbums.compactMap { value in
            guard let album = dictionary(value) else { return nil }
            let albumMID = firstNonEmptyString(album["albumMid"], album["mid"], album["pmid"])
            let providerID = albumMID
                ?? firstNonEmptyString(album["albumID"], album["id"])
            let title = cleanText(
                string(album["albumName"])
                    ?? string(album["name"])
                    ?? string(album["title"])
                    ?? ""
            )
            guard let providerID, !providerID.isEmpty, !title.isEmpty else { return nil }
            let artistName = cleanText(
                string(album["singerName"])
                    ?? string(album["singer"])
                    ?? ""
            )
            let artists = artistName.isEmpty ? [] : [
                MusicArtistSnapshot(
                    source: .qq,
                    providerID: artistID,
                    name: artistName,
                    artworkURL: qqArtistArtworkURL(for: artistID)
                ),
            ]
            let artworkMID = albumMID?.split(separator: "_").first.map(String.init)
            let artwork = artworkMID.map {
                "https://y.gtimg.cn/music/photo_new/T002R300x300M000\($0).jpg?max_age=2592000"
            }
            return MusicAlbumSnapshot(
                source: .qq,
                providerID: providerID,
                title: title,
                artists: artists,
                artworkURL: artwork,
                releaseDate: Self.albumReleaseDate(firstNonEmptyString(album["pubTime"], album["publishDate"], album["publicTime"]))
            )
        }
    }

    nonisolated private static func albumReleaseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: String(value.prefix(10)))
    }

    // MARK: - Home recommendations

    func newReleaseAlbums() async throws -> [MusicAlbumSnapshot] {
        let envelope = try await postMusicU(
            requestKey: "newAlbums", module: "newalbum.NewAlbumServer", method: "get_new_album_info",
            parameter: ["area": 1, "sin": 0, "num": 12],
            credential: nil, common: webCommon(credential: nil)
        )
        try Task.checkCancellation()
        let payload = dictionary(envelope["data"]) ?? envelope
        guard let albums = array(payload["albums"]) else { throw MusicServiceError.invalidResponse }
        return albums.compactMap(mapSearchAlbum)
    }

    func newReleaseTracks() async throws -> [MusicTrackSnapshot] {
        let envelope = try await postMusicU(
            requestKey: "newSongs",
            module: "newsong.NewSongServer",
            method: "get_new_song_info",
            parameter: ["type": 5],
            credential: nil,
            common: webCommon(credential: nil)
        )
        try Task.checkCancellation()
        let payload = dictionary(envelope["data"]) ?? envelope
        guard let songs = array(payload["songlist"]) else {
            throw MusicServiceError.invalidResponse
        }
        return Array(mapSearchTracks(songs).prefix(30))
    }

    func homeRecommendations(
        for account: MusicSourceAccount
    ) async throws -> MusicHomeRecommendations {
        try Task.checkCancellation()
        guard account.source == .qq else { throw MusicServiceError.sourceUnavailable }
        let snapshot = try await authenticatedCredentialSnapshot()
        guard let current = snapshot.credential,
              normalizedMusicID(current.musicID) == normalizedMusicID(account.userID) else {
            throw MusicServiceError.loginRequired
        }

        let playlistEnvelope = try await postMusicU(
            requestKey: "playlists",
            module: "music.playlist.PlaylistSquare",
            method: "GetRecommendFeed",
            parameter: ["From": 0, "Size": 25],
            credential: current,
            common: webCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )
        try Task.checkCancellation()
        let trackEnvelope = try await postMusicU(
            requestKey: "tracks",
            module: "newsong.NewSongServer",
            method: "get_new_song_info",
            parameter: ["type": 5],
            credential: current,
            common: webCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )

        let playlistPayload = dictionary(playlistEnvelope["data"]) ?? playlistEnvelope
        let trackPayload = dictionary(trackEnvelope["data"]) ?? trackEnvelope
        guard let rawPlaylists = array(playlistPayload["List"]),
              let rawTracks = array(trackPayload["songlist"]) else {
            throw MusicServiceError.invalidResponse
        }
        return MusicHomeRecommendations(
            playlists: mapRecommendedPlaylists(rawPlaylists, account: account),
            tracks: mapSearchTracks(rawTracks)
        )
    }

    func radioSections(
        for account: MusicSourceAccount?
    ) async throws -> [MusicRadioSectionSnapshot] {
        try Task.checkCancellation()
        guard account?.source == .qq || account == nil else {
            throw MusicServiceError.sourceUnavailable
        }
        let snapshot = try await optionalCredentialSnapshot()
        let current = snapshot.credential
        if let account, let current,
           normalizedMusicID(current.musicID) != normalizedMusicID(account.userID) {
            throw MusicServiceError.loginRequired
        }

        let envelope = try await postMusicU(
            requestKey: "radioList",
            module: "pf.radiosvr",
            method: "GetRadiolist",
            parameter: ["ct": "24"],
            credential: current,
            common: webCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )
        guard snapshot.revision == credentialRevision else { throw CancellationError() }
        let payload = dictionary(envelope["data"]) ?? envelope
        guard let groups = array(payload["radio_list"])
            ?? array(payload["radioList"]) else {
            throw MusicServiceError.invalidResponse
        }
        let sections = groups.compactMap(radioSection(from:))
        if !groups.isEmpty, sections.isEmpty {
            throw MusicServiceError.invalidResponse
        }
        return sections
    }

    func radioTracks(
        for station: MusicRadioStationSnapshot,
        account: MusicSourceAccount?
    ) async throws -> [MusicTrackSnapshot] {
        try Task.checkCancellation()
        guard station.source == .qq,
              !station.externalID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              account?.source == .qq || account == nil else {
            throw MusicServiceError.sourceUnavailable
        }
        let snapshot = try await optionalCredentialSnapshot()
        let current = snapshot.credential
        if let account, let current,
           normalizedMusicID(current.musicID) != normalizedMusicID(account.userID) {
            throw MusicServiceError.loginRequired
        }
        let radioID: Any
        if let numericID = Int64(station.externalID) {
            radioID = numericID
        } else {
            radioID = station.externalID
        }

        let envelope = try await postMusicU(
            requestKey: "radio",
            module: "music.radioProxy.MbTrackRadioSvr",
            method: "get_radio_track",
            parameter: [
                "id": radioID,
                "firstplay": 1,
                "num": 15,
            ],
            credential: current,
            common: webCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )
        guard snapshot.revision == credentialRevision else { throw CancellationError() }
        let payload = dictionary(envelope["data"]) ?? envelope
        guard let rawTracks = array(payload["tracks"])
            ?? array(payload["track"])
            ?? array(payload["songList"])
            ?? array(payload["vec_song"]) else {
            throw MusicServiceError.invalidResponse
        }
        let tracks = mapSearchTracks(rawTracks)
        if !rawTracks.isEmpty, tracks.isEmpty {
            throw MusicServiceError.invalidResponse
        }
        return tracks
    }

    private func radioSection(from value: Any) -> MusicRadioSectionSnapshot? {
        guard let group = dictionary(value) else { return nil }
        let title = cleanText(
            string(group["title"])
                ?? string(group["name"])
                ?? ""
        )
        let externalID = firstNonEmptyString(
            group["id"],
            group["group_id"],
            group["group_type"],
            group["groupId"]
        ) ?? displayFallbackProviderID(title)
        let rawRadios = array(group["list"])
            ?? array(group["radio_list"])
            ?? array(group["radioList"])
            ?? []
        let radios = rawRadios.compactMap(radioStation(from:))
        guard !title.isEmpty, !radios.isEmpty else { return nil }
        return MusicRadioSectionSnapshot(
            source: .qq,
            externalID: externalID,
            title: title,
            radios: radios
        )
    }

    private func radioStation(from value: Any) -> MusicRadioStationSnapshot? {
        guard let radio = dictionary(value),
              let externalID = firstNonEmptyString(
                radio["id"],
                radio["radio_id"],
                radio["radioId"]
              )
        else { return nil }
        let title = cleanText(
            string(radio["title"])
                ?? string(radio["radio_name"])
                ?? string(radio["radioName"])
                ?? string(radio["name"])
                ?? ""
        )
        guard !title.isEmpty else { return nil }
        let listenDescription = cleanText(string(radio["listenDesc"]) ?? "")
        let subtitle: String
        if !listenDescription.isEmpty {
            subtitle = listenDescription
        } else if let listenCount = int(radio["listenNum"]), listenCount > 0 {
            subtitle = "\(listenCount) 人收听"
        } else {
            subtitle = ""
        }
        return MusicRadioStationSnapshot(
            source: .qq,
            externalID: externalID,
            title: title,
            subtitle: subtitle,
            artworkURL: secureURLString(
                firstNonEmptyString(
                    radio["pic_url"],
                    radio["subscript_picurl"],
                    radio["radioImg"]
                )
            ),
            episodeCount: 0
        )
    }

    private func mapRecommendedPlaylists(
        _ rawPlaylists: [Any],
        account: MusicSourceAccount
    ) -> [MusicPlaylistSnapshot] {
        rawPlaylists.compactMap { value in
            guard let entry = dictionary(value) else { return nil }
            let playlist = dictionary(entry["Playlist"]) ?? entry
            let basic = dictionary(playlist["basic"]) ?? playlist
            guard let externalID = firstNonEmptyString(basic["tid"], basic["id"]),
                  !externalID.isEmpty else { return nil }
            let title = cleanText(
                string(basic["title"])
                    ?? string(basic["name"])
                    ?? ""
            )
            guard !title.isEmpty else { return nil }
            let creator = dictionary(basic["creator"]) ?? [:]
            let cover = dictionary(basic["cover"]) ?? [:]
            let artwork = secureURLString(
                firstNonEmptyString(
                    cover["small_url"],
                    cover["default_url"],
                    cover["medium_url"],
                    basic["cover"]
                )
            )
            return MusicPlaylistSnapshot(
                source: .qq,
                externalID: externalID,
                title: title,
                subtitle: cleanText(
                    string(creator["nick"])
                        ?? string(creator["name"])
                        ?? "QQ 音乐推荐"
                ),
                artworkURL: artwork,
                trackCount: max(0, int(basic["song_cnt"]) ?? int(basic["songNum"]) ?? 0),
                ownerAccountID: account.userID,
                kind: .playlist,
                isEditable: false
            )
        }
    }

    // MARK: - Lyrics

    func lyrics(for request: CatalogLyricsRequest) async throws -> SourceLyrics {
        try Task.checkCancellation()
        guard request.source == .qq else {
            throw MusicServiceError.sourceUnavailable
        }
        let lyricID = request.lyricID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let songMID = (lyricID?.isEmpty == false ? lyricID : nil)
            ?? request.playbackID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !songMID.isEmpty else {
            throw MusicServiceError.sourceUnavailable
        }
        return try await officialLyrics(songIdentifier: songMID)
    }

    private func officialLyrics(
        songIdentifier: String
    ) async throws -> SourceLyrics {
        var parameter: [String: Any] = ["trans": 1]
        if let numericID = Int64(songIdentifier), numericID > 0 {
            parameter["songID"] = numericID
        } else {
            parameter["songMID"] = songIdentifier
        }
        let envelope = try await postMusicU(
            requestKey: "req_0",
            module: "music.musichallSong.PlayLyricInfo",
            method: "GetPlayLyricInfo",
            parameter: parameter,
            credential: nil,
            common: nil
        )
        let payload = dictionary(envelope["data"]) ?? envelope
        guard let original = decodedLyricValue(
            firstStringValue(named: ["lyric"], in: payload)
        ), !original.isEmpty else {
            // The catalog layer treats an unavailable official lyric as a
            // signal to try pyncmd for this same source.
            throw MusicServiceError.sourceUnavailable
        }
        let translated = decodedLyricValue(
            firstStringValue(named: ["trans"], in: payload)
        )
        return SourceLyrics(
            original: original,
            translated: translated,
            provenance: .official
        )
    }

    // MARK: - Account playlists

    func playlists(for account: MusicSourceAccount) async throws -> [MusicPlaylistSnapshot] {
        try Task.checkCancellation()
        guard account.source == .qq else {
            throw MusicServiceError.sourceUnavailable
        }
        let snapshot = try await authenticatedCredentialSnapshot()
        guard let current = snapshot.credential else {
            throw MusicServiceError.loginRequired
        }
        guard normalizedMusicID(account.userID) == normalizedMusicID(current.musicID) else {
            throw MusicServiceError.loginRequired
        }
        let envelope = try await postMusicU(
            requestKey: "req_0",
            module: "music.musicasset.PlaylistBaseRead",
            method: "GetPlaylistByUin",
            parameter: [
                "uin": current.musicID,
                "bWithoutStatus": false,
            ],
            credential: current,
            common: webCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )
        let payload = dictionary(envelope["data"]) ?? envelope
        guard let rawPlaylists = firstArrayValue(named: ["v_playlist"], in: payload) else {
            throw MusicServiceError.invalidResponse
        }

        return rawPlaylists.compactMap { value -> MusicPlaylistSnapshot? in
            guard let playlist = dictionary(value),
                  let externalID = string(playlist["tid"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !externalID.isEmpty,
                  let mutationID = (string(playlist["dirId"]) ?? string(playlist["dirid"]))?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !mutationID.isEmpty else { return nil }
            let title = cleanText(
                string(playlist["dirName"])
                    ?? string(playlist["dirname"])
                    ?? string(playlist["name"])
                    ?? string(playlist["title"])
                    ?? string(playlist["dissname"])
                    ?? ""
            )
            guard !title.isEmpty else { return nil }
            let trackCount = max(
                0,
                int(playlist["songNum"])
                    ?? int(playlist["songnum"])
                    ?? int(playlist["songCount"])
                    ?? int(playlist["song_cnt"])
                    ?? 0
            )
            let artwork = secureURLString(
                string(playlist["picUrl"])
                    ?? string(playlist["picurl"])
                    ?? string(playlist["cover"])
                    ?? string(playlist["logo"])
            )
            return MusicPlaylistSnapshot(
                source: .qq,
                externalID: externalID,
                mutationID: mutationID,
                title: title,
                subtitle: account.nickname,
                artworkURL: artwork,
                trackCount: trackCount,
                ownerAccountID: account.userID,
                kind: mutationID == "201" ? .favorites : .playlist,
                isEditable: true
            )
        }
    }

    func playlistTracks(id: String) async throws -> [MusicTrackSnapshot] {
        try Task.checkCancellation()
        let playlistID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numericPlaylistID = Int64(playlistID), numericPlaylistID > 0 else {
            throw MusicServiceError.requestFailed("QQ 音乐歌单标识无效")
        }
        let snapshot = try await optionalCredentialSnapshot()

        do {
            return try await playlistTracks(id: numericPlaylistID, snapshot: snapshot)
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            return try await playlistTracks(
                id: numericPlaylistID,
                snapshot: credentialSnapshot(credential: nil)
            )
        }
    }

    private func playlistTracks(
        id playlistID: Int64,
        snapshot: QQCredentialSnapshot
    ) async throws -> [MusicTrackSnapshot] {
        let current = snapshot.credential
        let pageSize = 1_000
        let maximumPageCount = 50
        var songBegin = 0
        var accumulatedSongs: [Any] = []
        // These are complete ordered JSON pages, not song identifiers. They
        // only detect an upstream replay of an earlier page; repeated tracks
        // inside the playlist remain untouched and in their original order.
        var seenPagePayloads = Set<Data>()

        for _ in 0..<maximumPageCount {
            let envelope = try await postMusicU(
                requestKey: "req_0",
                module: "music.srfDissInfo.aiDissInfo",
                method: "uniform_get_Dissinfo",
                parameter: [
                    "disstid": playlistID,
                    "userinfo": 1,
                    "tag": 1,
                    "orderlist": 1,
                    "song_begin": songBegin,
                    "song_num": pageSize,
                    "onlysonglist": 0,
                    "enc_host_uin": "",
                ],
                credential: current,
                common: webCommon(credential: current),
                credentialRevision: snapshot.authenticatedRevision
            )
            let payload = dictionary(envelope["data"]) ?? envelope
            guard let pageSongs = firstArrayValue(named: ["songlist"], in: payload) else {
                throw MusicServiceError.invalidResponse
            }
            let declaredTotal = firstIntValue(
                named: ["total_song_num", "totalSongNum", "total", "songNum", "songnum"],
                in: payload
            )
            let hasMore = playlistPageHasMore(in: payload)

            if pageSongs.isEmpty {
                if hasMore == true || declaredTotal.map({ $0 > accumulatedSongs.count }) == true {
                    throw MusicServiceError.invalidResponse
                }
                return mapPlaylistTracks(accumulatedSongs)
            }

            let pagePayload: Data
            do {
                pagePayload = try JSONSerialization.data(
                    withJSONObject: pageSongs,
                    options: [.sortedKeys]
                )
            } catch {
                throw MusicServiceError.invalidResponse
            }
            guard seenPagePayloads.insert(pagePayload).inserted else {
                // A full repeated response while requesting a later offset is
                // evidence that the service ignored `song_begin`. Returning a
                // partial list would let synchronization delete valid tracks.
                throw MusicServiceError.invalidResponse
            }

            accumulatedSongs.append(contentsOf: pageSongs)
            let reachedDeclaredTotal = declaredTotal.map {
                $0 >= 0 && accumulatedSongs.count >= $0
            } ?? false
            let belowDeclaredTotal = declaredTotal.map { accumulatedSongs.count < $0 } ?? false
            // A provider may cap its actual page below song_num. Explicit
            // pagination evidence takes precedence over that short page.
            // Conflicting completion metadata must never become an
            // authoritative partial snapshot during account synchronization.
            if (hasMore == false && belowDeclaredTotal) || (hasMore == true && reachedDeclaredTotal) {
                throw MusicServiceError.invalidResponse
            }
            if reachedDeclaredTotal || hasMore == false
                || (hasMore == nil && declaredTotal == nil && pageSongs.count < pageSize) {
                return mapPlaylistTracks(accumulatedSongs)
            }
            songBegin += pageSongs.count
        }

        throw MusicServiceError.requestFailed("QQ 音乐歌单歌曲数量超过安全分页上限")
    }

    func playlistMutationContext(ownerAccountID: String) async throws -> MusicPlaylistMutationContext {
        let snapshot = try await authenticatedCredentialSnapshot()
        let context = MusicPlaylistMutationContext(source: source, ownerAccountID: ownerAccountID,
                                                   sessionID: String(snapshot.revision))
        try validateMutationBinding(context)
        return context
    }

    func validatePlaylistMutationContext(_ context: MusicPlaylistMutationContext) async throws {
        try validateMutationBinding(context)
    }

    private func validateMutationBinding(_ context: MusicPlaylistMutationContext) throws {
        try Task.checkCancellation()
        guard context.source == source, context.sessionID == String(credentialRevision),
              let credential, context.ownerAccountID.hasPrefix("qq:"),
              normalizedMusicID(String(context.ownerAccountID.dropFirst(3))) == normalizedMusicID(credential.musicID)
        else { throw CancellationError() }
    }

    func addTrack(id: String, providerType: Int?, to playlistID: String,
                  context: MusicPlaylistMutationContext) async throws {
        try await mutateTrack(id: id, providerType: providerType, playlistID: playlistID,
                              method: "AddSonglist", actionDescription: "添加到", binding: context)
    }

    func removeTrack(id: String, providerType: Int?, from playlistID: String,
                     context: MusicPlaylistMutationContext) async throws {
        try await mutateTrack(id: id, providerType: providerType, playlistID: playlistID,
                              method: "DelSonglist", actionDescription: "移出", binding: context)
    }

    func addTrack(id: String, to playlistID: String) async throws {
        try await addTrack(id: id, providerType: nil, to: playlistID)
    }

    func addTrack(id: String, providerType: Int?, to playlistID: String) async throws {
        try await mutateTrack(
            id: id,
            providerType: providerType,
            playlistID: playlistID,
            method: "AddSonglist",
            actionDescription: "添加到"
        )
    }

    func removeTrack(id: String, from playlistID: String) async throws {
        try await removeTrack(id: id, providerType: nil, from: playlistID)
    }

    func removeTrack(id: String, providerType: Int?, from playlistID: String) async throws {
        try await mutateTrack(
            id: id,
            providerType: providerType,
            playlistID: playlistID,
            method: "DelSonglist",
            actionDescription: "移出"
        )
    }

    private func mutateTrack(
        id: String,
        providerType: Int?,
        playlistID: String,
        method: String,
        actionDescription: String,
        binding: MusicPlaylistMutationContext? = nil
    ) async throws {
        try Task.checkCancellation()
        if let binding { try validateMutationBinding(binding) }
        let rawSongID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDirectoryID = playlistID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let songID = Int(rawSongID), songID > 0 else {
            throw MusicServiceError.requestFailed("QQ 音乐只接受数字歌曲标识进行歌单操作")
        }
        let songType = providerType ?? 0
        guard songType >= 0 else {
            throw MusicServiceError.requestFailed("QQ 音乐歌曲类型无效")
        }
        guard let directoryID = Int(rawDirectoryID), directoryID >= 0 else {
            throw MusicServiceError.requestFailed("QQ 音乐歌单写入标识无效")
        }
        let snapshot = try await authenticatedCredentialSnapshot()
        if let binding { try validateMutationBinding(binding) }
        guard let current = snapshot.credential else {
            throw MusicServiceError.loginRequired
        }
        let envelope = try await postMusicU(
            requestKey: "req_0",
            module: "music.musicasset.PlaylistDetailWrite",
            method: method,
            parameter: [
                "dirId": directoryID,
                "v_songInfo": [[
                    "songType": songType,
                    "songId": songID,
                ]],
            ],
            credential: current,
            common: webCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )
        try await validatePlaylistMutation(
            envelope,
            actionDescription: actionDescription,
            snapshot: snapshot
        )
        if let binding { try validateMutationBinding(binding) }
    }

    private func mapPlaylistTracks(_ rawSongs: [Any]) -> [MusicTrackSnapshot] {
        rawSongs.compactMap { value -> MusicTrackSnapshot? in
            guard let song = dictionary(value),
                  let numericID = int(song["id"]) ?? int(song["songid"]),
                  numericID > 0 else { return nil }
            let playbackID = firstNonEmptyString(
                song["mid"], song["songmid"], song["song_mid"]
            )
            let title = cleanText(string(song["title"]) ?? string(song["name"]) ?? "")
            guard let playbackID, !playbackID.isEmpty, !title.isEmpty else { return nil }

            let singerSnapshots: [MusicArtistSnapshot] = (array(song["singer"]) ?? array(song["singers"]) ?? [])
                .compactMap { value -> MusicArtistSnapshot? in
                    guard let singer = dictionary(value) else { return nil }
                    let name = cleanText(string(singer["name"]) ?? string(singer["title"]) ?? "")
                    guard !name.isEmpty else { return nil }
                    let singerMID = firstNonEmptyString(
                        singer["mid"],
                        singer["singer_mid"],
                        singer["singermid"]
                    )
                    let providerID = singerMID ?? firstNonEmptyString(
                        singer["id"],
                        singer["singer_id"]
                    )
                        ?? displayFallbackProviderID(name)
                    return MusicArtistSnapshot(
                        source: .qq,
                        providerID: providerID,
                        name: name,
                        artworkURL: qqArtistArtworkURL(for: singerMID)
                    )
                }
            let album = dictionary(song["album"]) ?? [:]
            let albumName = cleanText(
                string(album["name"])
                    ?? string(album["title"])
                    ?? string(song["albumname"])
                    ?? ""
            )
            let albumMID = firstNonEmptyString(
                album["mid"], album["pmid"], song["albummid"]
            )
            let albumProviderID = albumMID
                ?? firstNonEmptyString(album["id"], song["albumid"])
            let artwork = albumMID.flatMap { value -> String? in
                guard !value.isEmpty else { return nil }
                return "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(value).jpg?max_age=2592000"
            }
            let albumSnapshot = albumName.isEmpty ? nil : MusicAlbumSnapshot(
                source: .qq,
                providerID: albumProviderID ?? displayFallbackProviderID(
                    "\(albumName):\(singerSnapshots.map(\.providerID).joined(separator: ":"))"
                ),
                title: albumName,
                artists: singerSnapshots,
                artworkURL: artwork
            )
            return MusicTrackSnapshot(
                source: .qq,
                catalogID: String(numericID),
                playbackID: playbackID,
                providerType: int(song["type"]) ?? int(song["songtype"]),
                title: title,
                artists: singerSnapshots.map(\.name),
                album: albumName,
                pictureID: artwork,
                lyricID: playbackID,
                duration: max(0, double(song["interval"]) ?? double(song["duration"]) ?? 0),
                artistSnapshots: singerSnapshots,
                albumSnapshot: albumSnapshot
            )
        }
    }

    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL {
        try Task.checkCancellation()
        guard request.source == .qq, !request.playbackID.isEmpty else {
            throw MusicServiceError.streamUnavailable
        }
        let snapshot = try await optionalCredentialSnapshot()
        do {
            return try await officialStreamURL(
                playbackID: request.playbackID,
                providerType: request.providerType ?? 0,
                snapshot: snapshot
            )
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            // Public playback must still be tried after an optional session expires.
            return try await officialStreamURL(
                playbackID: request.playbackID,
                providerType: request.providerType ?? 0,
                snapshot: credentialSnapshot(credential: nil)
            )
        }
    }

    private func officialStreamURL(
        playbackID: String,
        providerType: Int,
        snapshot: QQCredentialSnapshot
    ) async throws -> URL {
        guard providerType >= 0 else { throw MusicServiceError.streamUnavailable }
        let current = snapshot.credential
        let envelope = try await postMusicU(
            requestKey: "music.vkey.GetEVkey.GetUrl",
            module: "music.vkey.GetEVkey",
            method: "GetUrl",
            parameter: [
                "guid": randomGUID(),
                "songmid": [playbackID],
                "songtype": [providerType],
                "uin": current?.musicID ?? "0",
                "loginflag": current == nil ? 0 : 1,
                "platform": "20",
                "xcdn": 1,
            ],
            credential: current,
            common: webCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )
        return try resolveStreamURL(
            envelope: envelope,
            playbackID: playbackID,
            defaultCDN: "https://ws6.stream.qqmusic.qq.com/"
        )
    }

    private func resolveStreamURL(
        envelope: [String: Any],
        playbackID: String,
        defaultCDN: String
    ) throws -> URL {
        let data = dictionary(envelope["data"]) ?? [:]
        let rawEntries = array(data["midurlinfo"]) ?? []
        let entries = rawEntries.compactMap(dictionary)
        let matchingEntries = entries.filter {
            guard let songMID = string($0["songmid"]) ?? string($0["mid"]),
                  !songMID.isEmpty else { return true }
            return songMID == playbackID
        }
        guard !matchingEntries.isEmpty else {
            throw MusicServiceError.streamUnavailable
        }

        let cdns = allCDNs(in: data, defaultCDN: defaultCDN)
        var responseCodes: [Int] = []
        for item in matchingEntries {
            if let result = int(item["result"]), result != 0 {
                responseCodes.append(result)
            }

            guard let rawPath = string(item["purl"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawPath.isEmpty else { continue }
            if let absoluteValue = secureURLString(rawPath),
               let absolute = validatedHTTPURL(absoluteValue) {
                return absolute
            }
            for cdn in cdns {
                guard let base = URL(string: ensureTrailingSlash(cdn)),
                      let url = URL(string: rawPath, relativeTo: base)?.absoluteURL,
                      let result = validatedHTTPURL(url.absoluteString) else { continue }
                return result
            }
        }

        // A response can contain more than one entry for the same song MID.
        // Prefer any valid official URL before classifying an earlier entry's
        // denial code, otherwise a rejected quality can hide a playable one.
        if !responseCodes.isEmpty {
            throw QQPlaybackFallbackPolicy.errorForUnavailableResponseCodes(responseCodes)
        }
        throw MusicServiceError.streamUnavailable
    }

    // MARK: - Login authorization

    private func finishQQAuthorization(
        callbackURL: URL,
        loginToken: String,
        generation: Int
    ) async throws -> MusicLoginState {
        try Task.checkCancellation()
        try ensureActiveLogin(token: loginToken, generation: generation)
        guard isValidQQCheckSignatureURL(callbackURL) else {
            throw MusicServiceError.requestFailed("QQ 登录授权地址不受信任")
        }
        var checkRequest = URLRequest(url: callbackURL)
        checkRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        checkRequest.setValue(activeQQLoginReferer, forHTTPHeaderField: "Referer")
        setActiveQQLoginCookies(on: &checkRequest)

        let (_, checkResponse) = try await perform(checkRequest, followRedirects: false)
        try ensureActiveLogin(token: loginToken, generation: generation)
        guard (300..<400).contains(checkResponse.statusCode) || (200..<300).contains(checkResponse.statusCode) else {
            throw MusicServiceError.requestFailed("QQ 登录授权校验失败（HTTP \(checkResponse.statusCode)）")
        }
        mergeActiveQQLoginCookies(responseCookieObjects(checkResponse, for: callbackURL))

        let authorizeURL = URL(string: "https://graph.qq.com/oauth2.0/authorize")!
        let authorizationCookies = activeQQLoginCookieValues(for: authorizeURL)
        guard let authorizationKey = firstNonEmptyString(
            authorizationCookies["p_skey"],
            authorizationCookies["p_lskey"],
            authorizationCookies["skey"],
            authorizationCookies["lskey"]
        ) else {
            let cookieNames = authorizationCookies.keys.sorted().joined(separator: ", ")
            let received = cookieNames.isEmpty ? "无" : cookieNames
            throw MusicServiceError.requestFailed(
                "QQ 登录授权会话不完整（收到 Cookie：\(received)），请刷新二维码重试"
            )
        }
        var authorizeRequest = URLRequest(url: authorizeURL)
        authorizeRequest.httpMethod = "POST"
        authorizeRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        authorizeRequest.setValue("https://graph.qq.com/", forHTTPHeaderField: "Referer")
        authorizeRequest.setValue("https://graph.qq.com", forHTTPHeaderField: "Origin")
        authorizeRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        authorizeRequest.setValue(cookieHeader(authorizationCookies), forHTTPHeaderField: "Cookie")
        let oauthState = UUID().uuidString.lowercased()
        authorizeRequest.httpBody = encodeForm([
            "response_type": "code",
            "client_id": "100497308",
            "redirect_uri": "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/",
            "scope": "get_user_info,get_app_friends",
            "state": oauthState,
            "switch": "",
            "from_ptlogin": "1",
            "src": "1",
            "update_auth": "1",
            "openapi": "1010_1030",
            "g_tk": String(hash33(authorizationKey, seed: 5381)),
            "auth_time": String(Int64(Date().timeIntervalSince1970 * 1_000)),
            "ui": UUID().uuidString.lowercased(),
        ])

        let (_, authorizeResponse) = try await perform(authorizeRequest, followRedirects: false)
        try ensureActiveLogin(token: loginToken, generation: generation)
        mergeActiveQQLoginCookies(responseCookieObjects(authorizeResponse, for: authorizeURL))
        guard (300..<400).contains(authorizeResponse.statusCode),
              let location = authorizeResponse.value(forHTTPHeaderField: "Location"),
              let redirectURL = URL(string: location),
              redirectURL.scheme?.lowercased() == "https",
              redirectURL.host?.lowercased() == "y.qq.com",
              redirectURL.path == "/portal/wx_redirect.html"
        else {
            throw MusicServiceError.requestFailed("QQ 登录授权返回了无效的回调地址")
        }
        let redirectParameters = queryItems(redirectURL)
        guard redirectParameters["state"] == oauthState,
              let code = redirectParameters["code"],
              !code.isEmpty else {
            throw MusicServiceError.requestFailed("QQ 登录授权未返回可用的 code")
        }

        let newCredential = try await exchangeLoginCredential(
            requestKey: "req",
            module: "QQConnectLogin.LoginServer",
            method: "QQLogin",
            parameter: ["code": code],
            loginType: 2,
            common: qqLoginExchangeCommon(),
            referer: redirectURL.absoluteString,
            includeActiveLoginCookies: true,
            missingCredentialMessage: "QQ 扫码成功，但 QQ 音乐未返回登录凭据"
        )
        try ensureActiveLogin(token: loginToken, generation: generation)

        let result = try await completeAuthorization(
            newCredential,
            loginToken: loginToken,
            generation: generation
        )
        activeQQLoginCookies = []
        return result
    }

    private func finishWeChatAuthorization(
        code: String,
        loginToken: String,
        generation: Int
    ) async throws -> MusicLoginState {
        try Task.checkCancellation()
        try ensureActiveLogin(token: loginToken, generation: generation)
        let newCredential = try await exchangeLoginCredential(
            requestKey: "req",
            module: "music.login.LoginServer",
            method: "Login",
            parameter: [
                "code": code,
                "strAppid": "wx48db31d50e334801",
            ],
            loginType: 1,
            common: weChatLoginExchangeCommon(),
            referer: "https://y.qq.com/portal/wx_redirect.html?login_type=2&surl=https://y.qq.com/",
            includeActiveLoginCookies: false,
            missingCredentialMessage: "微信扫码成功，但 QQ 音乐未返回登录凭据"
        )
        try ensureActiveLogin(token: loginToken, generation: generation)

        return try await completeAuthorization(
            newCredential,
            loginToken: loginToken,
            generation: generation
        )
    }

    private func completeAuthorization(
        _ newCredential: QQMusicCredential,
        loginToken: String,
        generation: Int
    ) async throws -> MusicLoginState {
        try ensureActiveLogin(token: loginToken, generation: generation)

        guard let account = try await fetchAccount(
            using: newCredential,
            invalidateOnExpired: false,
            expectedRevision: nil
        ) else {
            throw MusicServiceError.requestFailed("登录成功，但未能读取 QQ 音乐账号信息")
        }
        try ensureActiveLogin(token: loginToken, generation: generation)
        let oldCredential = credential

        // Publish the new revision before awaiting Keychain. This makes every
        // request using the previous credential stale before persistence can
        // interleave with an expiration response.
        credential = newCredential
        credentialRevision &+= 1
        let publishedRevision = credentialRevision
        didLoadStoredCredential = true
        credentialLoadTask = nil

        do {
            try await persistCredential(
                newCredential,
                mutationRevision: publishedRevision
            )
        } catch {
            if let rollbackRevision = rollbackPublishedCredential(
                newCredential,
                restoring: oldCredential,
                publishedRevision: publishedRevision
            ) {
                await rollbackStalePersist(
                    newCredential,
                    restoring: oldCredential,
                    expectedRevision: rollbackRevision
                )
            }
            throw error
        }

        do {
            try ensureActiveLogin(token: loginToken, generation: generation)
            try ensurePublishedCredential(newCredential, revision: publishedRevision)
        } catch {
            if let rollbackRevision = rollbackPublishedCredential(
                newCredential,
                restoring: oldCredential,
                publishedRevision: publishedRevision
            ) {
                await rollbackStalePersist(
                    newCredential,
                    restoring: oldCredential,
                    expectedRevision: rollbackRevision
                )
            }
            throw error
        }

        activeLoginToken = nil
        return .authenticated(account)
    }

    private func ensureActiveGeneration(_ generation: Int) throws {
        try Task.checkCancellation()
        guard generation == authorizationGeneration else { throw CancellationError() }
    }

    private func ensureActiveLogin(token: String, generation: Int) throws {
        try Task.checkCancellation()
        guard generation == authorizationGeneration, activeLoginToken == token else {
            throw CancellationError()
        }
    }

    private func ensurePublishedCredential(
        _ expected: QQMusicCredential,
        revision: UInt64
    ) throws {
        guard credentialRevision == revision,
              credential?.storedValues == expected.storedValues else {
            throw CancellationError()
        }
    }

    // MARK: - Account

    private func fetchAccount(
        using current: QQMusicCredential,
        invalidateOnExpired: Bool,
        expectedRevision: UInt64?
    ) async throws -> MusicSourceAccount? {
        let token = hash33(current.musicKey, seed: 5381)
        let url = try makeURL(
            "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg",
            query: [
                "g_tk": String(token),
                "format": "json",
                "inCharset": "utf-8",
                "outCharset": "utf-8",
                "notice": "0",
                "cid": "205360838",
                "ct": "24",
                "needNewCode": "0",
                "loginUin": current.musicID,
                "hostUin": "0",
                "userid": "0",
                "reqfrom": "1",
                "reqtype": "0",
            ]
        )
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.webOrigin + "/", forHTTPHeaderField: "Referer")
        request.setValue(credentialCookieHeader(current), forHTTPHeaderField: "Cookie")

        let (responseData, response) = try await perform(request)
        guard (200..<300).contains(response.statusCode),
              let object = try? JSONSerialization.jsonObject(with: responseData),
              let root = dictionary(object) else {
            throw MusicServiceError.invalidResponse
        }
        let code = int(root["code"]) ?? 0
        if Self.credentialExpiredCodes.contains(code) {
            if invalidateOnExpired, let expectedRevision {
                guard try await invalidateCredential(ifRevision: expectedRevision) else {
                    throw CancellationError()
                }
            }
            throw MusicServiceError.loginExpired
        }
        if let expectedRevision, expectedRevision != credentialRevision {
            throw CancellationError()
        }
        if code != 0 {
            try await throwBusinessError(
                code: code,
                payload: root,
                hadCredential: true,
                expectedRevision: expectedRevision
            )
        }
        guard let data = dictionary(root["data"]),
              let creator = dictionary(data["creator"]) else { return nil }

        // The profile response can expose a QQ UIN (or another public-facing
        // identifier). Keep the account identity aligned with the musicid in
        // the authenticated credential, which is what musicu APIs authorize.
        let userID = current.musicID
        let nickname = string(creator["nick"])
            ?? string(creator["nickname"])
            ?? "QQ 音乐用户"
        let avatar = secureURLString(
            string(creator["headpic"])
                ?? string(creator["avatarUrl"])
                ?? string(creator["avatarurl"])
        )
        return MusicSourceAccount(source: .qq, userID: userID, nickname: nickname, avatarURL: avatar)
    }

    // MARK: - QQ Music transport

    private func exchangeLoginCredential(
        requestKey: String,
        module: String,
        method: String,
        parameter: [String: Any],
        loginType: Int,
        common: [String: Any],
        referer: String,
        includeActiveLoginCookies: Bool,
        missingCredentialMessage: String
    ) async throws -> QQMusicCredential {
        let result = try await postMusicUResponse(
            requestKey: requestKey,
            module: module,
            method: method,
            parameter: parameter,
            credential: nil,
            common: common,
            contentType: "application/x-www-form-urlencoded",
            endpoints: Self.loginExchangeURLs,
            referer: referer,
            accept: "*/*",
            includeActiveLoginCookies: includeActiveLoginCookies
        )
        var jsonCredentialData = dictionary(result.envelope["data"]) ?? [:]

        // The browser callback relies on Set-Cookie, while some deployments
        // also return the same fields in JSON. Accept either representation so
        // a successful OAuth exchange is not rejected merely because the
        // upstream selected the cookie response shape.
        let cookieMusicID = firstNonEmptyString(
            result.cookies["qqmusic_uin"],
            result.cookies["wxuin"],
            result.cookies["uin"]
        ).map(normalizedMusicID)
        let cookieMusicKey = firstNonEmptyString(
            result.cookies["qm_keyst"],
            result.cookies["qqmusic_key"]
        )
        if let jsonMusicID = firstNonEmptyString(
            jsonCredentialData["musicid"],
            jsonCredentialData["str_musicid"]
        ) {
            jsonCredentialData["musicid"] = normalizedMusicID(jsonMusicID)
        }
        if let returnedLoginType = int(jsonCredentialData["loginType"]),
           returnedLoginType != loginType {
            throw MusicServiceError.invalidResponse
        }
        if jsonCredentialData["loginType"] == nil {
            jsonCredentialData["loginType"] = loginType
        }

        if let jsonMusicID = firstNonEmptyString(
            jsonCredentialData["musicid"],
            jsonCredentialData["str_musicid"]
        ), let cookieMusicID, normalizedMusicID(jsonMusicID) != cookieMusicID {
            throw MusicServiceError.invalidResponse
        }
        if let jsonMusicKey = firstNonEmptyString(jsonCredentialData["musickey"]),
           let cookieMusicKey, jsonMusicKey != cookieMusicKey {
            throw MusicServiceError.invalidResponse
        }
        if firstNonEmptyString(
            jsonCredentialData["musicid"],
            jsonCredentialData["str_musicid"]
        ) == nil, let cookieMusicID {
            jsonCredentialData["musicid"] = cookieMusicID
        }
        if firstNonEmptyString(jsonCredentialData["musickey"]) == nil,
           let cookieMusicKey {
            jsonCredentialData["musickey"] = cookieMusicKey
        }

        for key in QQMusicCredential.providerCookieKeys {
            if let value = result.cookies[key], !value.isEmpty {
                jsonCredentialData[key] = value
            }
        }
        guard let credential = QQMusicCredential(response: jsonCredentialData) else {
            throw MusicServiceError.requestFailed(missingCredentialMessage)
        }
        return credential
    }

    private func postMusicU(
        requestKey: String,
        module: String,
        method: String,
        parameter: [String: Any],
        credential current: QQMusicCredential?,
        common: [String: Any]? = nil,
        credentialRevision expectedRevision: UInt64? = nil,
        contentType: String = "application/json"
    ) async throws -> [String: Any] {
        try await postMusicUResponse(
            requestKey: requestKey,
            module: module,
            method: method,
            parameter: parameter,
            credential: current,
            common: common,
            credentialRevision: expectedRevision,
            contentType: contentType
        ).envelope
    }

    private func postMusicUResponse(
        requestKey: String,
        module: String,
        method: String,
        parameter: [String: Any],
        credential current: QQMusicCredential?,
        common: [String: Any]? = nil,
        credentialRevision expectedRevision: UInt64? = nil,
        contentType: String = "application/json",
        endpoints: [URL]? = nil,
        referer: String? = nil,
        accept: String? = nil,
        includeActiveLoginCookies: Bool = false
    ) async throws -> (envelope: [String: Any], cookies: [String: String]) {
        try Task.checkCancellation()
        guard current == nil || expectedRevision != nil else {
            throw MusicServiceError.invalidResponse
        }
        var body: [String: Any] = [
            requestKey: [
                "module": module,
                "method": method,
                "param": parameter,
            ],
        ]
        if let common {
            body["comm"] = common
        }
        let payload: Data
        do {
            payload = try JSONSerialization.data(withJSONObject: body)
        } catch {
            throw MusicServiceError.requestFailed("无法生成 QQ 音乐请求数据")
        }

        // Resource APIs use the website's current signed/encrypted transport.
        // Login exchange explicitly supplies the plaintext musicu endpoints
        // because those OAuth callback services still use that contract.
        let usesOfficialEncryptedTransport = endpoints == nil
        let requestEndpoints: [URL]
        let requestBody: Data
        let requestContentType: String
        if usesOfficialEncryptedTransport {
            requestEndpoints = [try musicSRequestURL(payload: payload)]
            requestBody = try encryptMusicSPayload(payload)
            requestContentType = "text/plain"
        } else {
            requestEndpoints = endpoints?.isEmpty == false ? endpoints! : [Self.musicUURL]
            requestBody = payload
            requestContentType = contentType
        }
        var transportResult: (data: Data, response: HTTPURLResponse, endpoint: URL)?
        for (index, endpoint) in requestEndpoints.enumerated() {
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue(referer ?? Self.webOrigin + "/", forHTTPHeaderField: "Referer")
            request.setValue(Self.webOrigin, forHTTPHeaderField: "Origin")
            request.setValue(requestContentType, forHTTPHeaderField: "Content-Type")
            if let accept {
                request.setValue(accept, forHTTPHeaderField: "Accept")
            }
            if let current {
                request.setValue(credentialCookieHeader(current), forHTTPHeaderField: "Cookie")
            } else if includeActiveLoginCookies {
                setActiveQQLoginCookies(on: &request)
            }
            request.httpBody = requestBody

            do {
                let (data, response) = try await perform(request)
                if (200..<300).contains(response.statusCode) {
                    transportResult = (data, response, endpoint)
                    break
                }
                guard index < requestEndpoints.count - 1 else {
                    throw MusicServiceError.requestFailed(
                        "QQ 音乐请求失败（HTTP \(response.statusCode)）"
                    )
                }
            } catch let error as MusicServiceError {
                if case .transientNetwork = error,
                   index < requestEndpoints.count - 1 {
                    continue
                }
                throw error
            }
        }
        guard let transportResult else {
            throw MusicServiceError.transientNetwork("QQ 音乐请求失败，请稍后重试")
        }
        let data = usesOfficialEncryptedTransport
            ? try decryptMusicSResponse(transportResult.data)
            : transportResult.data
        let response = transportResult.response
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = dictionary(object) else {
            throw MusicServiceError.invalidResponse
        }
        if let topCode = int(root["code"]), topCode != 0 {
            try await throwBusinessError(
                code: topCode,
                payload: root,
                hadCredential: current != nil,
                expectedRevision: expectedRevision
            )
        }

        let alternativeKey = "\(module).\(method)"
        guard let envelope = dictionary(root[requestKey])
            ?? dictionary(root[module])
            ?? dictionary(root[alternativeKey])
            ?? root.values.compactMap(dictionary).first(where: { $0["code"] != nil && $0["data"] != nil })
        else { throw MusicServiceError.invalidResponse }

        let code = int(envelope["code"]) ?? 0
        if code != 0 {
            try await throwBusinessError(
                code: code,
                payload: envelope,
                hadCredential: current != nil,
                expectedRevision: expectedRevision
            )
        }
        if current != nil,
           let expectedRevision,
           expectedRevision != credentialRevision {
            throw CancellationError()
        }
        return (envelope, responseCookies(response, for: transportResult.endpoint))
    }

    private func musicSRequestURL(payload: Data) throws -> URL {
        guard var components = URLComponents(
            url: Self.musicSURL,
            resolvingAgainstBaseURL: false
        ) else {
            throw MusicServiceError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(
                name: "_",
                value: String(Int64(Date().timeIntervalSince1970 * 1_000))
            ),
            URLQueryItem(name: "encoding", value: "ag-1"),
            URLQueryItem(name: "sign", value: musicSSign(payload)),
        ]
        guard let url = components.url else {
            throw MusicServiceError.invalidResponse
        }
        return url
    }

    /// Generates the website `zzc` signature from the exact bytes that are
    /// subsequently encrypted and posted. Do not re-serialize the JSON after
    /// this point: even equivalent JSON with a different key order will fail.
    private func musicSSign(_ payload: Data) -> String {
        let digest = Array(Insecure.SHA1.hash(data: payload))
        let uppercaseHex = digest.map { String(format: "%02X", $0) }.joined()
        let hexCharacters = Array(uppercaseHex)
        let prefixIndexes = [23, 14, 6, 36, 16, 40, 7, 19]
        let suffixIndexes = [16, 1, 32, 12, 19, 27, 8, 5]
        let scramble: [UInt8] = [
            89, 39, 179, 150, 218, 82, 58, 252, 177, 52,
            186, 123, 120, 64, 242, 133, 143, 161, 121, 179,
        ]
        let prefix = prefixIndexes.compactMap { index in
            hexCharacters.indices.contains(index) ? hexCharacters[index] : nil
        }
        let mixedDigest = Data(zip(scramble, digest).map { pair in
            pair.0 ^ pair.1
        })
            .base64EncodedString()
            .filter { $0 != "/" && $0 != "+" && $0 != "=" }
        let suffix = suffixIndexes.compactMap { index in
            hexCharacters.indices.contains(index) ? hexCharacters[index] : nil
        }
        return ("zzc" + String(prefix) + mixedDigest + String(suffix)).lowercased()
    }

    private func encryptMusicSPayload(_ payload: Data) throws -> Data {
        guard let keyData = data(fromHex: Self.musicSAESKeyHex) else {
            throw MusicServiceError.invalidResponse
        }
        do {
            let nonce = AES.GCM.Nonce()
            let sealedBox = try AES.GCM.seal(
                payload,
                using: SymmetricKey(data: keyData),
                nonce: nonce
            )
            guard let combined = sealedBox.combined else {
                throw MusicServiceError.invalidResponse
            }
            // musics.fcg expects standard Base64 text, not URL-safe Base64.
            return Data(combined.base64EncodedString().utf8)
        } catch let error as MusicServiceError {
            throw error
        } catch {
            throw MusicServiceError.requestFailed("无法加密 QQ 音乐请求数据")
        }
    }

    private func decryptMusicSResponse(_ encrypted: Data) throws -> Data {
        guard let keyData = data(fromHex: Self.musicSResponseXORKeyHex),
              !keyData.isEmpty else {
            throw MusicServiceError.invalidResponse
        }
        let key = Array(keyData)
        return Data(encrypted.enumerated().map { index, byte in
            byte ^ key[index % key.count]
        })
    }

    private func data(fromHex value: String) -> Data? {
        guard value.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(value.count / 2)
        var index = value.startIndex
        while index < value.endIndex {
            let nextIndex = value.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<nextIndex], radix: 16) else {
                return nil
            }
            bytes.append(byte)
            index = nextIndex
        }
        return Data(bytes)
    }

    private func throwBusinessError(
        code: Int,
        payload: [String: Any],
        hadCredential: Bool,
        expectedRevision: UInt64?
    ) async throws -> Never {
        try QQPlaybackFallbackPolicy.validateCredentialRevision(
            hadCredential: hadCredential,
            expectedRevision: expectedRevision,
            currentRevision: credentialRevision
        )
        let detail = message(in: payload)
        switch code {
        case 1000, 104400, 104401:
            if hadCredential {
                guard try await invalidateCredential(
                    ifRevision: expectedRevision
                ) else {
                    throw CancellationError()
                }
                throw MusicServiceError.loginExpired
            }
            throw MusicServiceError.requestFailed(
                detail?.isEmpty == false ? detail! : "QQ 音乐匿名请求暂时不可用（\(code)）"
            )
        case 20279:
            throw MusicServiceError.requestFailed("QQ 音乐登录设备数量已达上限，请先在官方客户端移除旧设备")
        case 20277, 20278, 20450:
            throw MusicServiceError.requestFailed("QQ 音乐账号当前受限，暂时无法登录")
        case 104604:
            throw MusicServiceError.requestFailed("QQ 音乐操作过于频繁，请稍后重试")
        case 104003, 104004, 104013:
            throw QQPlaybackFallbackPolicy.error(forResponseCode: code)
        default:
            throw MusicServiceError.requestFailed(
                detail?.isEmpty == false ? detail! : "QQ 音乐接口返回错误（\(code)）"
            )
        }
    }

    private func webCommon(credential current: QQMusicCredential?) -> [String: Any] {
        let token = current.map { hash33($0.musicKey, seed: 5381) } ?? 5381
        return [
            "ct": 24,
            "cv": 4_747_474,
            "platform": "yqq.json",
            "uin": current?.musicID ?? "0",
            "g_tk": token,
            "g_tk_new_20200303": token,
            "format": "json",
            "inCharset": "utf-8",
            "outCharset": "utf-8",
            "notice": 0,
            "needNewCode": 1,
        ]
    }

    private func qqLoginExchangeCommon() -> [String: Any] {
        let cookies = activeQQLoginCookieValues(for: Self.musicUURL)
        let key = firstNonEmptyString(
            cookies["qqmusic_key"],
            cookies["p_skey"],
            cookies["skey"],
            cookies["p_lskey"],
            cookies["lskey"]
        )
        return baseLoginExchangeCommon(gTK: key.map { hash33($0, seed: 5381) } ?? 5381)
    }

    private func weChatLoginExchangeCommon() -> [String: Any] {
        var common = baseLoginExchangeCommon(gTK: 5381)
        common["tmeAppID"] = "qqmusic"
        common["tmeLoginType"] = "1"
        return common
    }

    private func baseLoginExchangeCommon(gTK: Int) -> [String: Any] {
        [
            "g_tk": gTK,
            "platform": "yqq",
            "ct": 24,
            "cv": 0,
        ]
    }

    // MARK: - Credential storage

    private var validCredential: QQMusicCredential? {
        guard let credential, !credential.isExpired else { return nil }
        return credential
    }

    private func credentialSnapshot(
        credential: QQMusicCredential?
    ) -> QQCredentialSnapshot {
        QQCredentialSnapshot(credential: credential, revision: credentialRevision)
    }

    private func optionalCredentialSnapshot() async throws -> QQCredentialSnapshot {
        do {
            try await loadStoredCredentialIfNeeded()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return credentialSnapshot(credential: validCredential)
        }
        if let current = validCredential {
            return credentialSnapshot(credential: current)
        }
        if credential != nil {
            let expiredRevision = credentialRevision
            _ = try? await invalidateCredential(ifRevision: expiredRevision)
        }
        return credentialSnapshot(credential: validCredential)
    }

    private func authenticatedCredentialSnapshot() async throws -> QQCredentialSnapshot {
        let snapshot = try await optionalCredentialSnapshot()
        guard snapshot.credential != nil else {
            throw MusicServiceError.loginRequired
        }
        return snapshot
    }

    private func loadStoredCredentialIfNeeded() async throws {
        guard !didLoadStoredCredential else { return }
        let task: Task<[String: String]?, Error>
        if let credentialLoadTask {
            task = credentialLoadTask
        } else {
            let newTask = Task { try await KeychainSessionStore.shared.load(for: .qq) }
            credentialLoadTask = newTask
            task = newTask
        }

        do {
            let stored = try await task.value
            if !didLoadStoredCredential {
                credential = stored.flatMap(QQMusicCredential.init(stored:))
                credentialRevision &+= 1
                didLoadStoredCredential = true
                credentialLoadTask = nil
            }
        } catch {
            credentialLoadTask = nil
            if error is CancellationError { throw CancellationError() }
            throw MusicServiceError.requestFailed("无法读取 QQ 音乐登录信息：\(error.localizedDescription)")
        }
    }

    private func persistCredential(
        _ value: QQMusicCredential,
        mutationRevision: UInt64
    ) async throws {
        do {
            guard try await KeychainSessionStore.shared.save(
                value.storedValues,
                for: .qq,
                mutationRevision: mutationRevision
            ) else {
                throw CancellationError()
            }
        } catch {
            if error is CancellationError { throw CancellationError() }
            throw MusicServiceError.requestFailed("无法安全保存 QQ 音乐登录信息：\(error.localizedDescription)")
        }
    }

    private func rollbackStalePersist(
        _ stale: QQMusicCredential,
        restoring previous: QQMusicCredential?,
        expectedRevision: UInt64
    ) async {
        guard credentialRevision == expectedRevision else { return }
        guard let stored = try? await KeychainSessionStore.shared.load(for: .qq),
              stored == stale.storedValues,
              credentialRevision == expectedRevision else { return }
        if let previous {
            _ = try? await KeychainSessionStore.shared.save(
                previous.storedValues,
                for: .qq,
                mutationRevision: expectedRevision
            )
        } else {
            _ = try? await KeychainSessionStore.shared.delete(
                for: .qq,
                mutationRevision: expectedRevision
            )
        }
    }

    private func rollbackPublishedCredential(
        _ published: QQMusicCredential,
        restoring previous: QQMusicCredential?,
        publishedRevision: UInt64
    ) -> UInt64? {
        guard credentialRevision == publishedRevision,
              credential?.storedValues == published.storedValues else { return nil }
        credential = previous
        credentialRevision &+= 1
        didLoadStoredCredential = true
        credentialLoadTask = nil
        return credentialRevision
    }

    @discardableResult
    private func invalidateCredential(ifRevision expectedRevision: UInt64?) async throws -> Bool {
        if let expectedRevision, expectedRevision != credentialRevision { return false }
        credential = nil
        credentialRevision &+= 1
        let invalidatedRevision = credentialRevision
        didLoadStoredCredential = true
        credentialLoadTask = nil
        do {
            guard try await KeychainSessionStore.shared.delete(
                for: .qq,
                mutationRevision: invalidatedRevision
            ) else {
                return false
            }
        } catch {
            guard credentialRevision == invalidatedRevision else { return false }
            await MusicSessionEventBus.shared.sessionExpired(for: .qq)
            throw MusicServiceError.requestFailed("无法清除已失效的 QQ 音乐登录信息：\(error.localizedDescription)")
        }
        guard credentialRevision == invalidatedRevision else { return false }
        await MusicSessionEventBus.shared.sessionExpired(for: .qq)
        return true
    }

    // MARK: - HTTP helpers

    private func perform(
        _ request: URLRequest,
        followRedirects: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            let result: (Data, URLResponse)
            if followRedirects {
                result = try await session.data(for: request)
            } else {
                result = try await session.data(for: request, delegate: QQNoRedirectDelegate.shared)
            }
            try Task.checkCancellation()
            guard let response = result.1 as? HTTPURLResponse else {
                throw MusicServiceError.invalidResponse
            }
            return (result.0, response)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as MusicServiceError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost:
                throw MusicServiceError.transientNetwork("无法连接 QQ 音乐，请检查网络后重试")
            case .timedOut:
                throw MusicServiceError.transientNetwork("QQ 音乐响应超时，请稍后重试")
            default:
                throw MusicServiceError.transientNetwork("QQ 音乐请求失败：\(error.localizedDescription)")
            }
        } catch {
            throw MusicServiceError.transientNetwork("QQ 音乐请求失败：\(error.localizedDescription)")
        }
    }

    private func responseCookies(_ response: HTTPURLResponse, for url: URL) -> [String: String] {
        responseCookieObjects(response, for: url).reduce(into: [:]) {
            $0[$1.name] = $1.value
        }
    }

    private func responseCookieObjects(
        _ response: HTTPURLResponse,
        for url: URL
    ) -> [QQLoginCookie] {
        response.allHeaderFields.flatMap { item -> [QQLoginCookie] in
            guard String(describing: item.key).caseInsensitiveCompare("Set-Cookie") == .orderedSame
            else { return [] }

            let headerValues: [String]
            if let value = item.value as? String {
                headerValues = [value]
            } else if let values = item.value as? [String] {
                headerValues = values
            } else if let values = item.value as? NSArray {
                headerValues = values.compactMap { $0 as? String }
            } else {
                headerValues = [String(describing: item.value)]
            }

            return headerValues.flatMap { value in
                HTTPCookie.cookies(
                    withResponseHeaderFields: ["Set-Cookie": value],
                    for: url
                ).map(QQLoginCookie.init)
            }
        }
    }

    private func mergeActiveQQLoginCookies(_ cookies: [QQLoginCookie]) {
        for cookie in cookies {
            activeQQLoginCookies.removeAll { $0.storageKey == cookie.storageKey }
            if !cookie.isExpired, !cookie.value.isEmpty {
                activeQQLoginCookies.append(cookie)
            }
        }
        activeQQLoginCookies.removeAll { $0.isExpired }
    }

    private func activeQQLoginCookieValue(named name: String) -> String? {
        activeQQLoginCookies.last { $0.name == name && !$0.isExpired }?.value
    }

    private func activeQQLoginCookieValues(for url: URL) -> [String: String] {
        activeQQLoginCookies
            .filter { $0.matches(url) }
            .reduce(into: [:]) { result, cookie in
                result[cookie.name] = cookie.value
            }
    }

    private func setActiveQQLoginCookies(on request: inout URLRequest) {
        guard let url = request.url else { return }
        let cookies = activeQQLoginCookieValues(for: url)
        if !cookies.isEmpty {
            request.setValue(cookieHeader(cookies), forHTTPHeaderField: "Cookie")
        }
    }

    private func credentialCookieHeader(_ value: QQMusicCredential) -> String {
        var cookies = [
            "uin": value.musicID,
            "qqmusic_uin": value.musicID,
            "qqmusic_key": value.musicKey,
            "qm_keyst": value.musicKey,
            // Website login_type is QQ=1 / WeChat=2. It is intentionally the
            // inverse of the TME API loginType enum stored in the credential.
            "login_type": value.loginType == 1 ? "2" : "1",
        ]
        for key in QQMusicCredential.providerCookieKeys {
            if let stored = value.values[key], !stored.isEmpty {
                cookies[key] = stored
            }
        }
        if value.loginType == 1 {
            cookies["wxuin"] = value.values["wxuin"] ?? value.musicID
            cookies["wxopenid"] = value.values["wxopenid"] ?? value.values["openid"]
            cookies["wxrefresh_token"] = value.values["wxrefresh_token"]
                ?? value.values["refresh_token"]
            cookies["wxunionid"] = value.values["wxunionid"] ?? value.values["unionid"]
        } else {
            cookies["psrf_qqopenid"] = value.values["psrf_qqopenid"]
                ?? value.values["openid"]
            cookies["psrf_qqaccess_token"] = value.values["psrf_qqaccess_token"]
                ?? value.values["access_token"]
            cookies["psrf_qqrefresh_token"] = value.values["psrf_qqrefresh_token"]
                ?? value.values["refresh_token"]
            cookies["psrf_qqunionid"] = value.values["psrf_qqunionid"]
                ?? value.values["unionid"]
        }
        cookies = cookies.filter { !$0.value.isEmpty }
        return cookieHeader(cookies)
    }

    private func cookieHeader(_ cookies: [String: String]) -> String {
        cookies.keys.sorted().map { "\($0)=\(cookies[$0]!)" }.joined(separator: "; ")
    }

    private func makeURL(_ value: String, query: [String: String]) throws -> URL {
        guard var components = URLComponents(string: value) else {
            throw MusicServiceError.invalidResponse
        }
        components.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
        guard let url = components.url else { throw MusicServiceError.invalidResponse }
        return url
    }

    private func isValidQQCheckSignatureURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "ssl.ptlogin2.graph.qq.com",
              url.path == "/check_sig",
              url.user == nil,
              url.password == nil,
              url.port == nil || url.port == 443 else {
            return false
        }
        let parameters = queryItems(url)
        return parameters["uin"]?.isEmpty == false
            && parameters["ptsigx"]?.isEmpty == false
            && parameters["s_url"] == "https://graph.qq.com/oauth2.0/login_jump"
    }

    private func encodeForm(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let value = fields.keys.sorted().map { key in
            let item = fields[key] ?? ""
            return "\(key)=\(item.addingPercentEncoding(withAllowedCharacters: allowed) ?? item)"
        }.joined(separator: "&")
        return Data(value.utf8)
    }

    // MARK: - Value helpers

    private static let credentialExpiredCodes: Set<Int> = [1000, 104400, 104401]
    private func dictionary(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    private func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    private func string(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private func firstNonEmptyString(_ values: Any?...) -> String? {
        values.lazy.compactMap(string).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty }
    }

    private func int(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let number = value as? NSNumber { return number.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }

    private func double(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let number = value as? NSNumber { return number.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }

    private func firstStringValue(
        named keys: [String],
        in value: Any?,
        depth: Int = 0
    ) -> String? {
        guard depth <= 5, let value else { return nil }
        if let object = dictionary(value) {
            for key in keys {
                if let result = string(object[key]) { return result }
            }
            for nested in object.values {
                if let result = firstStringValue(named: keys, in: nested, depth: depth + 1) {
                    return result
                }
            }
        } else if let values = array(value) {
            for nested in values {
                if let result = firstStringValue(named: keys, in: nested, depth: depth + 1) {
                    return result
                }
            }
        }
        return nil
    }

    private func firstArrayValue(
        named keys: [String],
        in value: Any?,
        depth: Int = 0
    ) -> [Any]? {
        guard depth <= 5, let value else { return nil }
        if let object = dictionary(value) {
            for key in keys {
                if let result = array(object[key]) { return result }
                if let nested = object[key],
                   let result = firstArrayValue(named: keys, in: nested, depth: depth + 1) {
                    return result
                }
            }
            for nested in object.values {
                if let result = firstArrayValue(named: keys, in: nested, depth: depth + 1) {
                    return result
                }
            }
        } else if let values = array(value) {
            for nested in values {
                if let result = firstArrayValue(named: keys, in: nested, depth: depth + 1) {
                    return result
                }
            }
        }
        return nil
    }

    private func firstIntValue(
        named keys: [String],
        in value: Any?,
        depth: Int = 0
    ) -> Int? {
        guard depth <= 4, let value else { return nil }
        if let object = dictionary(value) {
            for key in keys {
                if let result = int(object[key]) { return result }
            }
            for nested in object.values {
                if let result = firstIntValue(named: keys, in: nested, depth: depth + 1) {
                    return result
                }
            }
        } else if let values = array(value) {
            for nested in values {
                if let result = firstIntValue(named: keys, in: nested, depth: depth + 1) {
                    return result
                }
            }
        }
        return nil
    }

    private func firstBoolValue(
        named keys: [String],
        in value: Any?,
        depth: Int = 0
    ) -> Bool? {
        guard depth <= 4, let value else { return nil }
        if let object = dictionary(value) {
            for key in keys {
                guard let rawValue = object[key] else { continue }
                if let result = rawValue as? Bool { return result }
                if let number = rawValue as? NSNumber { return number.intValue != 0 }
                if let text = rawValue as? String {
                    switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                    case "1", "true", "yes": return true
                    case "0", "false", "no": return false
                    default: break
                    }
                }
            }
            for nested in object.values {
                if let result = firstBoolValue(named: keys, in: nested, depth: depth + 1) {
                    return result
                }
            }
        } else if let values = array(value) {
            for nested in values {
                if let result = firstBoolValue(named: keys, in: nested, depth: depth + 1) {
                    return result
                }
            }
        }
        return nil
    }

    private func playlistPageHasMore(in payload: [String: Any]) -> Bool? {
        if let hasMore = firstBoolValue(
            named: ["hasmore", "hasMore", "has_more"],
            in: payload
        ) {
            return hasMore
        }
        if let isFinished = firstBoolValue(named: ["bFinish"], in: payload) {
            return !isFinished
        }
        return nil
    }

    private func decodedLyricValue(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let data = Data(base64Encoded: trimmed),
           let decoded = String(data: data, encoding: .utf8) {
            let decodedTrimmed = decoded
                .replacingOccurrences(of: "&#10;", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !decodedTrimmed.isEmpty { return decodedTrimmed }
        }
        return trimmed
    }

    private func validatePlaylistMutation(
        _ envelope: [String: Any],
        actionDescription: String,
        snapshot: QQCredentialSnapshot
    ) async throws {
        guard let payload = dictionary(envelope["data"]) else {
            throw MusicServiceError.invalidResponse
        }
        if let failure = firstMutationFailure(in: payload) {
            try await throwBusinessError(
                code: failure.code,
                payload: failure.payload,
                hadCredential: snapshot.credential != nil,
                expectedRevision: snapshot.authenticatedRevision
            )
        }
        if containsFailedMutationFlag(in: payload) {
            throw MusicServiceError.requestFailed(
                message(in: payload) ?? "QQ 音乐未能将歌曲\(actionDescription)歌单"
            )
        }
    }

    private func firstMutationFailure(
        in value: Any?,
        depth: Int = 0
    ) -> (code: Int, payload: [String: Any])? {
        guard depth <= 4, let value else { return nil }
        if let object = dictionary(value) {
            for key in ["code", "ret", "retcode", "retCode"] {
                if let code = int(object[key]), code != 0 {
                    return (code, object)
                }
            }
            for nested in object.values {
                if let failure = firstMutationFailure(in: nested, depth: depth + 1) {
                    return failure
                }
            }
        } else if let values = array(value) {
            for nested in values {
                if let failure = firstMutationFailure(in: nested, depth: depth + 1) {
                    return failure
                }
            }
        }
        return nil
    }

    private func containsFailedMutationFlag(
        in value: Any?,
        depth: Int = 0
    ) -> Bool {
        guard depth <= 4, let value else { return false }
        if let object = dictionary(value) {
            if let success = object["success"] as? Bool, !success { return true }
            return object.values.contains {
                containsFailedMutationFlag(in: $0, depth: depth + 1)
            }
        }
        if let values = array(value) {
            return values.contains {
                containsFailedMutationFlag(in: $0, depth: depth + 1)
            }
        }
        return false
    }

    private func message(in object: [String: Any]) -> String? {
        string(object["msg"])
            ?? string(object["message"])
            ?? dictionary(object["data"]).flatMap { string($0["msg"]) ?? string($0["message"]) }
    }

    private func queryItems(_ url: URL) -> [String: String] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [:] }
        return (components.queryItems ?? []).reduce(into: [:]) { result, item in
            if let value = item.value { result[item.name] = value }
        }
    }

    private func parsePTUICallback(_ value: String) -> [String]? {
        guard let open = value.range(of: "ptuiCB("),
              let close = value[open.upperBound...].lastIndex(of: ")") else { return nil }
        let body = value[open.upperBound..<close]
        let pattern = #"'((?:\\.|[^'])*)'"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        let source = String(body)
        let range = NSRange(source.startIndex..., in: source)
        return expression.matches(in: source, range: range).compactMap { match in
            guard let swiftRange = Range(match.range(at: 1), in: source) else { return nil }
            return String(source[swiftRange]).replacingOccurrences(of: #"\'"#, with: "'")
        }
    }

    private func parseWeChatUUID(_ value: String) -> String? {
        firstRegexCapture(in: value, pattern: #"uuid=([^\"]+)\""#)
    }

    private func parseWeChatStatus(
        _ value: String
    ) -> (code: Int, authorizationCode: String?)? {
        guard let rawCode = firstRegexCapture(
            in: value,
            pattern: #"window\.wx_errcode=(\d+);"#
        ), let code = Int(rawCode) else { return nil }
        let authorizationCode = firstRegexCapture(
            in: value,
            pattern: #"window\.wx_code='([^']*)'"#
        )
        return (code, authorizationCode)
    }

    private func firstRegexCapture(in value: String, pattern: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        let fullRange = NSRange(value.startIndex..., in: value)
        guard let match = expression.firstMatch(in: value, range: fullRange),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: value) else { return nil }
        return String(value[range])
    }

    private func hash33(_ value: String, seed: UInt32) -> Int {
        var result = seed
        for byte in value.utf8 {
            result = result &* 33 &+ UInt32(byte)
        }
        return Int(result & 0x7fff_ffff)
    }

    private func randomGUID() -> String {
        String(UInt64.random(in: 0..<10_000_000_000))
    }

    private func cleanText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "<em>", with: "")
            .replacingOccurrences(of: "</em>", with: "")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizedMusicID(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("o"), trimmed.dropFirst().allSatisfy(\.isNumber) else {
            return trimmed
        }
        return String(trimmed.dropFirst())
    }

    private func qqArtistArtworkURL(for singerMID: String?) -> String? {
        guard let singerMID,
              singerMID.range(
                of: #"^[A-Za-z0-9]{14}$"#,
                options: .regularExpression
              ) != nil else { return nil }
        return "https://y.gtimg.cn/music/photo_new/T001R300x300M000\(singerMID).jpg?max_age=2592000"
    }

    private func qqMusicVideoArtworkURL(
        for mediaMID: String?,
        videoID: String?
    ) -> String? {
        guard let mediaMID,
              mediaMID.range(
                of: "^[A-Za-z0-9]+$",
                options: .regularExpression
              ) != nil else { return nil }
        let variant = videoID?.first?.isLowercase == true ? "101" : "103"
        return "https://y.gtimg.cn/music/photo_new/T015R640x360M\(variant)\(mediaMID).jpg?max_age=2592000"
    }

    private func displayFallbackProviderID(_ value: String) -> String {
        let normalized = cleanText(value)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return "display:\(normalized)"
    }

    private func secureURLString(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value.hasPrefix("http://") ? "https://" + value.dropFirst(7) : value
    }

    private func validatedHTTPURL(_ value: String) -> URL? {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host?.lowercased(),
              host == "qqmusic.qq.com"
                || host.hasSuffix(".qqmusic.qq.com")
                || host == "aqqmusic.tc.qq.com",
              url.user == nil,
              url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        return url
    }

    private func allCDNs(in data: [String: Any], defaultCDN: String) -> [String] {
        var candidates: [String] = []
        for key in ["thirdip", "sip"] {
            if let value = string(data[key]), !value.isEmpty {
                candidates.append(value)
            }
            if let values = array(data[key]) {
                candidates.append(contentsOf: values.compactMap(string).filter { !$0.isEmpty })
            }
        }
        candidates.append(defaultCDN)

        var seen = Set<String>()
        return candidates.compactMap(secureURLString).filter { value in
            guard validatedHTTPURL(value) != nil else { return false }
            return seen.insert(ensureTrailingSlash(value)).inserted
        }
    }

    private func ensureTrailingSlash(_ value: String) -> String {
        value.hasSuffix("/") ? value : value + "/"
    }

}

extension QQMusicService: MusicCatalogDetailService, MusicHomeRecommendationService {}

nonisolated private struct QQLoginCookie: Sendable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let isSecure: Bool
    let expiresDate: Date?

    init(_ cookie: HTTPCookie) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain.lowercased()
        path = cookie.path.isEmpty ? "/" : cookie.path
        isSecure = cookie.isSecure
        expiresDate = cookie.expiresDate
    }

    var storageKey: String {
        "\(name.lowercased())|\(domain)|\(path)"
    }

    var isExpired: Bool {
        expiresDate.map { $0 <= .now } ?? false
    }

    func matches(_ url: URL) -> Bool {
        guard !isExpired,
              let host = url.host?.lowercased(),
              !host.isEmpty else { return false }
        if isSecure, url.scheme?.lowercased() != "https" { return false }

        let cookieDomain = domain.trimmingCharacters(
            in: CharacterSet(charactersIn: ".")
        )
        guard host == cookieDomain || host.hasSuffix(".\(cookieDomain)") else {
            return false
        }

        let requestPath = url.path.isEmpty ? "/" : url.path
        return requestPath.hasPrefix(path)
    }
}

nonisolated private struct QQCredentialSnapshot: Sendable {
    let credential: QQMusicCredential?
    let revision: UInt64

    var authenticatedRevision: UInt64? {
        credential == nil ? nil : revision
    }
}

nonisolated private struct QQMusicCredential: Sendable {
    static let providerCookieKeys: Set<String> = [
        "qm_keyst", "wxopenid", "wxrefresh_token", "wxunionid", "login_type", "wxuin",
        "lqm_keyst", "lwxuin", "psrf_qqaccess_token", "psrf_qqopenid",
        "psrf_qqrefresh_token", "psrf_qqunionid",
    ]

    let musicID: String
    let musicKey: String
    let loginType: Int
    let values: [String: String]

    init?(response: [String: Any]) {
        let responseKeys: Set<String> = [
            "openid", "refresh_token", "access_token", "expired_at", "musicid", "musickey",
            "unionid", "str_musicid", "refresh_key", "musickeyCreateTime", "keyExpiresIn",
            "first_login", "bindAccountType", "needRefreshKeyIn", "encryptUin", "loginType",
        ]
        let allowedKeys = responseKeys.union(Self.providerCookieKeys)
        let normalized = response.reduce(into: [String: String]()) { result, item in
            guard allowedKeys.contains(item.key) else { return }
            if let value = item.value as? String {
                result[item.key] = value
            } else if let value = item.value as? NSNumber {
                result[item.key] = value.stringValue
            }
        }
        self.init(stored: normalized)
    }

    init?(stored: [String: String]) {
        let musicID = stored["musicid"] ?? stored["str_musicid"] ?? ""
        let musicKey = stored["musickey"] ?? ""
        guard !musicID.isEmpty, !musicKey.isEmpty else { return nil }
        self.musicID = musicID
        self.musicKey = musicKey
        self.loginType = Int(stored["loginType"] ?? "") ?? (musicKey.hasPrefix("W_X") ? 1 : 2)
        self.values = stored
    }

    var storedValues: [String: String] { values }

    var isExpired: Bool {
        if let explicitExpiry = Int64(values["expired_at"] ?? ""),
           explicitExpiry > 1_000_000_000 {
            let expirySeconds = explicitExpiry > 10_000_000_000
                ? explicitExpiry / 1_000
                : explicitExpiry
            return Int64(Date().timeIntervalSince1970) >= expirySeconds
        }
        guard let created = Int64(values["musickeyCreateTime"] ?? ""),
              let lifetime = Int64(values["keyExpiresIn"] ?? ""),
              created > 0, lifetime > 0 else { return false }
        return Int64(Date().timeIntervalSince1970) >= created + lifetime
    }
}

nonisolated private final class QQNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = QQNoRedirectDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
