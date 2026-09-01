import Foundation

/// Direct, source-isolated QQ Music Web API client.
///
/// QR-login cookies are kept only for the duration of the authorization
/// exchange. The source-specific Keychain item contains only the final QQ
/// Music credential returned by QQ Music's QQ/WeChat login exchange.
actor QQMusicService: MusicSourceService {
    static let shared = QQMusicService()

    nonisolated let source: CatalogSource = .qq
    nonisolated let supportedLoginMethods: [MusicLoginMethod] = [.wechat, .qq]

    private static let musicUURL = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!
    private static let webOrigin = "https://y.qq.com"
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"

    private let session: URLSession
    private var credential: QQMusicCredential?
    private var didLoadStoredCredential = false
    private var credentialLoadTask: Task<[String: String]?, Error>?
    private var credentialRevision: UInt64 = 0
    private var authorizationGeneration = 0
    private var activeLoginToken: String?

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
            guard let current = validCredential else { return nil }
            let revision = credentialRevision
            return try await fetchAccount(
                using: current,
                invalidateOnExpired: true,
                expectedRevision: revision
            )
        } catch {
            return nil
        }
    }

    func beginQRCodeLogin(method: MusicLoginMethod) async throws -> MusicLoginTicket {
        try Task.checkCancellation()
        authorizationGeneration &+= 1
        let generation = authorizationGeneration
        activeLoginToken = nil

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

        let url = try makeURL(
            "https://ssl.ptlogin2.qq.com/ptqrshow",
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
            ]
        )
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")

        let (data, response) = try await perform(request)
        guard generation == authorizationGeneration else { throw CancellationError() }
        guard (200..<300).contains(response.statusCode), !data.isEmpty else {
            throw MusicServiceError.requestFailed("QQ 音乐登录二维码加载失败（HTTP \(response.statusCode)）")
        }
        let cookies = responseCookies(response, for: url)
        guard let qrsig = cookies["qrsig"], !qrsig.isEmpty else {
            throw MusicServiceError.requestFailed("QQ 音乐未返回二维码登录标识，请重试")
        }
        try ensureActiveGeneration(generation)
        activeLoginToken = qrsig
        return MusicLoginTicket(source: .qq, method: .qq, token: qrsig, qrCode: .imageData(data))
    }

    private func beginWeChatQRCodeLogin(generation: Int) async throws -> MusicLoginTicket {
        let connectURL = try makeURL(
            "https://open.weixin.qq.com/connect/qrconnect",
            query: [
                "appid": "wx48db31d50e334801",
                "redirect_uri": "https://y.qq.com/portal/wx_redirect.html?login_type=2&surl=https://y.qq.com/",
                "response_type": "code",
                "scope": "snsapi_login",
                "state": "STATE",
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

        let url = try makeURL(
            "https://ssl.ptlogin2.qq.com/ptqrlogin",
            query: [
                "u1": "https://graph.qq.com/oauth2.0/login_jump",
                "ptqrtoken": String(hash33(ticket.token, seed: 0) & 0x7fff_ffff),
                "ptredirect": "0",
                "h": "1",
                "t": "1",
                "g": "1",
                "from_ui": "1",
                "ptlang": "2052",
                "action": "0-0-\(Int64(Date().timeIntervalSince1970 * 1_000))",
                "js_ver": "20102616",
                "js_type": "1",
                "pt_uistyle": "40",
                "aid": "716027609",
                "daid": "383",
                "pt_3rd_aid": "100497308",
                "has_onekey": "1",
            ]
        )
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue(cookieHeader(["qrsig": ticket.token]), forHTTPHeaderField: "Cookie")

        let (data, response) = try await perform(request)
        guard generation == authorizationGeneration, activeLoginToken == ticket.token else {
            throw CancellationError()
        }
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
            return .expired
        case 68:
            throw MusicServiceError.requestFailed("已拒绝 QQ 音乐登录，请重新扫码")
        case 0:
            guard arguments.count >= 3, let callbackURL = URL(string: arguments[2]) else {
                throw MusicServiceError.requestFailed("QQ 扫码成功，但没有返回授权地址")
            }
            let callbackParameters = queryItems(callbackURL)
            guard let uin = callbackParameters["uin"], !uin.isEmpty,
                  let sigx = callbackParameters["ptsigx"], !sigx.isEmpty else {
                throw MusicServiceError.requestFailed("QQ 扫码成功，但授权参数不完整")
            }

            return try await finishQQAuthorization(
                uin: uin,
                sigx: sigx,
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
        authorizationGeneration &+= 1
        activeLoginToken = nil
        credential = nil
        credentialRevision &+= 1
        didLoadStoredCredential = true
        credentialLoadTask = nil
        try? await KeychainSessionStore.shared.delete(for: .qq)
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
        if !results.isEmpty {
            CatalogResponseDiagnostics.mappedSearch(source: .qq, page: page, tracks: results)
            return results
        }
        let legacyResults = try await legacyWebSearch(
            keyword,
            page: page,
            limit: limit,
            snapshot: snapshot
        )
        CatalogResponseDiagnostics.mappedSearch(
            source: .qq,
            page: page,
            tracks: legacyResults
        )
        return legacyResults
    }

    private func legacyWebSearch(
        _ keyword: String,
        page: Int,
        limit: Int,
        snapshot: QQCredentialSnapshot
    ) async throws -> [MusicTrackSnapshot] {
        let current = snapshot.credential
        let url = try makeURL(
            "https://c.y.qq.com/soso/fcgi-bin/client_search_cp",
            query: [
                "w": keyword,
                "format": "json",
                "p": String(page),
                "n": String(min(max(limit, 1), 50)),
                "cr": "1",
            ]
        )
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.webOrigin + "/", forHTTPHeaderField: "Referer")
        if let current {
            request.setValue(credentialCookieHeader(current), forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await perform(request)
        guard (200..<300).contains(response.statusCode),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = dictionary(object) else {
            throw MusicServiceError.invalidResponse
        }
        let code = int(root["code"]) ?? 0
        if Self.credentialExpiredCodes.contains(code), current != nil {
            _ = try? await invalidateCredential(ifRevision: snapshot.authenticatedRevision)
            throw MusicServiceError.loginExpired
        }
        guard code == 0 else {
            throw MusicServiceError.requestFailed(
                message(in: root) ?? "QQ 音乐搜索失败（\(code)）"
            )
        }
        let dataObject = dictionary(root["data"]) ?? [:]
        let songObject = dictionary(dataObject["song"]) ?? [:]
        return mapSearchTracks(array(songObject["list"]) ?? [])
    }

    private func mapSearchTracks(_ rawSongs: [Any]) -> [MusicTrackSnapshot] {
        rawSongs.compactMap { value -> MusicTrackSnapshot? in
            guard let song = dictionary(value) else { return nil }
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
                let providerID = firstNonEmptyString(
                    singer["mid"],
                    singer["singer_mid"],
                    singer["singermid"],
                    singer["id"],
                    singer["singer_id"]
                )
                    ?? displayFallbackProviderID(name)
                return MusicArtistSnapshot(
                    source: .qq,
                    providerID: providerID,
                    name: name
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
        let snapshot = try await optionalCredentialSnapshot()

        do {
            return try await officialLyrics(songMID: songMID, snapshot: snapshot)
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            return try await officialLyrics(
                songMID: songMID,
                snapshot: credentialSnapshot(credential: nil)
            )
        }
    }

    private func officialLyrics(
        songMID: String,
        snapshot: QQCredentialSnapshot
    ) async throws -> SourceLyrics {
        let current = snapshot.credential
        let envelope = try await postMusicU(
            requestKey: "req_0",
            module: "music.musichallSong.PlayLyricInfo",
            method: "GetPlayLyricInfo",
            parameter: [
                "songMid": songMID,
                "trans": 1,
            ],
            credential: current,
            common: appCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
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
        guard account.userID == current.musicID else {
            throw MusicServiceError.loginRequired
        }
        let envelope = try await postMusicU(
            requestKey: "req_0",
            module: "music.musicasset.PlaylistBaseRead",
            method: "GetPlaylistByUin",
            parameter: ["uin": current.musicID],
            credential: current,
            common: appCommon(credential: current),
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
        guard !playlistID.isEmpty else {
            throw MusicServiceError.requestFailed("QQ 音乐歌单标识无效")
        }
        let snapshot = try await optionalCredentialSnapshot()

        do {
            return try await playlistTracks(id: playlistID, snapshot: snapshot)
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            return try await playlistTracks(
                id: playlistID,
                snapshot: credentialSnapshot(credential: nil)
            )
        }
    }

    private func playlistTracks(
        id playlistID: String,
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
                module: "music.srfDissInfo.DissInfo",
                method: "CgiGetDiss",
                parameter: [
                    "disstid": playlistID,
                    "dirid": 0,
                    "tag": true,
                    "song_begin": songBegin,
                    "song_num": pageSize,
                    "userinfo": true,
                    "orderlist": true,
                    "onlysonglist": false,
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
                $0 > 0 && accumulatedSongs.count >= $0
            } ?? false
            if reachedDeclaredTotal || hasMore == false || pageSongs.count < pageSize {
                return mapPlaylistTracks(accumulatedSongs)
            }
            songBegin += pageSongs.count
        }

        throw MusicServiceError.requestFailed("QQ 音乐歌单歌曲数量超过安全分页上限")
    }

    func addTrack(id: String, to playlistID: String) async throws {
        try await mutateTrack(
            id: id,
            playlistID: playlistID,
            method: "AddSonglist",
            actionDescription: "添加到"
        )
    }

    func removeTrack(id: String, from playlistID: String) async throws {
        try await mutateTrack(
            id: id,
            playlistID: playlistID,
            method: "DelSonglist",
            actionDescription: "移出"
        )
    }

    private func mutateTrack(
        id: String,
        playlistID: String,
        method: String,
        actionDescription: String
    ) async throws {
        try Task.checkCancellation()
        let rawSongID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDirectoryID = playlistID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let songID = Int(rawSongID), songID > 0 else {
            throw MusicServiceError.requestFailed("QQ 音乐只接受数字歌曲标识进行歌单操作")
        }
        guard let directoryID = Int(rawDirectoryID), directoryID >= 0 else {
            throw MusicServiceError.requestFailed("QQ 音乐歌单写入标识无效")
        }
        let snapshot = try await authenticatedCredentialSnapshot()
        guard let current = snapshot.credential else {
            throw MusicServiceError.loginRequired
        }
        let envelope = try await postMusicU(
            requestKey: "req_0",
            module: "music.musicasset.PlaylistDetailWrite",
            method: method,
            parameter: [
                "dirId": directoryID,
                "tid": 0,
                "bFmtUtf8": true,
                "v_songInfo": [[
                    "songType": 0,
                    "songId": songID,
                ]],
            ],
            credential: current,
            common: appCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )
        try await validatePlaylistMutation(
            envelope,
            actionDescription: actionDescription,
            snapshot: snapshot
        )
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
                    let providerID = firstNonEmptyString(
                        singer["mid"],
                        singer["singer_mid"],
                        singer["singermid"],
                        singer["id"],
                        singer["singer_id"]
                    )
                        ?? displayFallbackProviderID(name)
                    return MusicArtistSnapshot(
                        source: .qq,
                        providerID: providerID,
                        name: name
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
                snapshot: snapshot
            )
        } catch MusicServiceError.loginExpired where snapshot.credential != nil {
            return try await officialStreamURL(
                playbackID: request.playbackID,
                snapshot: credentialSnapshot(credential: nil)
            )
        }
    }

    private func officialStreamURL(
        playbackID: String,
        snapshot: QQCredentialSnapshot
    ) async throws -> URL {
        let current = snapshot.credential
        let guid = randomGUID()
        let fileNames = playbackFileNames(for: playbackID)
        let songMIDs = Array(repeating: playbackID, count: fileNames.count)
        let songTypes = Array(repeating: 0, count: fileNames.count)

        do {
            let envelope = try await postMusicU(
                requestKey: "vkey.GetVkeyServer.CgiGetVkey",
                module: "vkey.GetVkeyServer",
                method: "CgiGetVkey",
                parameter: [
                    "guid": guid,
                    "filename": fileNames,
                    "songmid": songMIDs,
                    "songtype": songTypes,
                    "uin": current?.musicID ?? "0",
                    "loginflag": current == nil ? 0 : 1,
                    "platform": "20",
                ],
                credential: current,
                common: playbackCommon(credential: current),
                compatibilityFallbackCodes: [1000],
                credentialRevision: snapshot.authenticatedRevision
            )
            return try resolveStreamURL(
                envelope: envelope,
                playbackID: playbackID,
                defaultCDN: "https://ws6.stream.qqmusic.qq.com/"
            )
        } catch is QQMusicCompatibilityError {
            return try await compatibleStreamURL(
                playbackID: playbackID,
                guid: guid,
                snapshot: snapshot
            )
        } catch MusicServiceError.streamUnavailable {
            return try await compatibleStreamURL(
                playbackID: playbackID,
                guid: guid,
                snapshot: snapshot
            )
        }
    }

    /// Compatibility path used by current QQ desktop/Web responses. This is a
    /// second QQ Music endpoint, never a cross-source playback fallback.
    private func compatibleStreamURL(
        playbackID: String,
        guid: String,
        snapshot: QQCredentialSnapshot
    ) async throws -> URL {
        let current = snapshot.credential
        let fileNames = playbackFileNames(for: playbackID)
        let songMIDs = Array(repeating: playbackID, count: fileNames.count)
        let songTypes = Array(repeating: 0, count: fileNames.count)

        do {
            let envelope = try await postMusicU(
                requestKey: "music.vkey.GetEVkey.CgiGetEVkey",
                module: "music.vkey.GetEVkey",
                method: "CgiGetEVkey",
                parameter: [
                    "guid": guid,
                    "filename": fileNames,
                    "songmid": songMIDs,
                    "songtype": songTypes,
                    "uin": current?.musicID ?? "0",
                    "loginflag": current == nil ? 0 : 1,
                    "platform": "20",
                ],
                credential: current,
                common: playbackCommon(credential: current),
                compatibilityFallbackCodes: [1000],
                credentialRevision: snapshot.authenticatedRevision
            )
            return try resolveStreamURL(
                envelope: envelope,
                playbackID: playbackID,
                defaultCDN: "https://isure.stream.qqmusic.qq.com/"
            )
        } catch is QQMusicCompatibilityError {
            // Older deployments may expose only UrlGetVkey.
        } catch MusicServiceError.streamUnavailable {
            // Try the legacy endpoint without hiding account/permission errors.
        }

        return try await legacyStreamURL(
            playbackID: playbackID,
            guid: guid,
            fileNames: fileNames,
            songMIDs: songMIDs,
            songTypes: songTypes,
            snapshot: snapshot
        )
    }

    private func legacyStreamURL(
        playbackID: String,
        guid: String,
        fileNames: [String],
        songMIDs: [String],
        songTypes: [Int],
        snapshot: QQCredentialSnapshot
    ) async throws -> URL {
        let current = snapshot.credential
        let envelope = try await postMusicU(
            requestKey: "music.vkey.GetVkey.UrlGetVkey",
            module: "music.vkey.GetVkey",
            method: "UrlGetVkey",
            parameter: [
                "uin": current?.musicID ?? "0",
                "filename": fileNames,
                "guid": guid,
                "songmid": songMIDs,
                "songtype": songTypes,
                "ctx": 0,
            ],
            credential: current,
            common: playbackCommon(credential: current),
            credentialRevision: snapshot.authenticatedRevision
        )
        return try resolveStreamURL(
            envelope: envelope,
            playbackID: playbackID,
            defaultCDN: "https://isure.stream.qqmusic.qq.com/"
        )
    }

    private func resolveStreamURL(
        envelope: [String: Any],
        playbackID: String,
        defaultCDN: String
    ) throws -> URL {
        let data = dictionary(envelope["data"]) ?? [:]
        let rawEntries = array(data["midurlinfo"])
            ?? array(data["urlinfo"])
            ?? array(data["data"])
            ?? []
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
        var deferredPlaybackError: MusicServiceError?
        for item in matchingEntries {
            if let result = int(item["result"]), result != 0 {
                switch result {
                case 1000:
                    throw QQMusicCompatibilityError.unsupported(code: result)
                case 104003, 104004, 104013:
                    if deferredPlaybackError == nil {
                        deferredPlaybackError = playbackError(code: result)
                    }
                    continue
                default:
                    continue
                }
            }

            for key in ["purl", "wifiurl", "flowurl"] {
                guard let rawPath = string(item[key])?.trimmingCharacters(in: .whitespacesAndNewlines),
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
        }
        if let deferredPlaybackError {
            throw deferredPlaybackError
        }
        throw MusicServiceError.streamUnavailable
    }

    // MARK: - Login authorization

    private func finishQQAuthorization(
        uin: String,
        sigx: String,
        loginToken: String,
        generation: Int
    ) async throws -> MusicLoginState {
        try Task.checkCancellation()
        try ensureActiveLogin(token: loginToken, generation: generation)
        let checkURL = try makeURL(
            "https://ssl.ptlogin2.graph.qq.com/check_sig",
            query: [
                "uin": uin,
                "pttype": "1",
                "service": "ptqrlogin",
                "nodirect": "0",
                "ptsigx": sigx,
                "s_url": "https://graph.qq.com/oauth2.0/login_jump",
                "ptlang": "2052",
                "ptredirect": "100",
                "aid": "716027609",
                "daid": "383",
                "j_later": "0",
                "low_login_hour": "0",
                "regmaster": "0",
                "pt_login_type": "3",
                "pt_aid": "0",
                "pt_aaid": "16",
                "pt_light": "0",
                "pt_3rd_aid": "100497308",
            ]
        )
        var checkRequest = URLRequest(url: checkURL)
        checkRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        checkRequest.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")

        let (_, checkResponse) = try await perform(checkRequest, followRedirects: false)
        try ensureActiveLogin(token: loginToken, generation: generation)
        guard (300..<400).contains(checkResponse.statusCode) || (200..<300).contains(checkResponse.statusCode) else {
            throw MusicServiceError.requestFailed("QQ 登录授权校验失败（HTTP \(checkResponse.statusCode)）")
        }
        let authorizationCookies = responseCookies(checkResponse, for: checkURL)
        guard let pSKey = authorizationCookies["p_skey"], !pSKey.isEmpty else {
            throw MusicServiceError.requestFailed("QQ 登录授权未返回 p_skey，请重新扫码")
        }

        let authorizeURL = URL(string: "https://graph.qq.com/oauth2.0/authorize")!
        var authorizeRequest = URLRequest(url: authorizeURL)
        authorizeRequest.httpMethod = "POST"
        authorizeRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        authorizeRequest.setValue("https://graph.qq.com/", forHTTPHeaderField: "Referer")
        authorizeRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        authorizeRequest.setValue(cookieHeader(authorizationCookies), forHTTPHeaderField: "Cookie")
        authorizeRequest.httpBody = encodeForm([
            "response_type": "code",
            "client_id": "100497308",
            "redirect_uri": "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/",
            "scope": "get_user_info,get_app_friends",
            "state": "state",
            "switch": "",
            "from_ptlogin": "1",
            "src": "1",
            "update_auth": "1",
            "openapi": "1010_1030",
            "g_tk": String(hash33(pSKey, seed: 5381)),
            "auth_time": String(Int64(Date().timeIntervalSince1970 * 1_000)),
            "ui": UUID().uuidString.lowercased(),
        ])

        let (_, authorizeResponse) = try await perform(authorizeRequest, followRedirects: false)
        try ensureActiveLogin(token: loginToken, generation: generation)
        guard (300..<400).contains(authorizeResponse.statusCode),
              let location = authorizeResponse.value(forHTTPHeaderField: "Location"),
              let redirectURL = URL(string: location),
              let code = queryItems(redirectURL)["code"],
              !code.isEmpty else {
            throw MusicServiceError.requestFailed("QQ 登录授权未返回可用的 code")
        }

        let envelope = try await postMusicU(
            requestKey: "req",
            module: "QQConnectLogin.LoginServer",
            method: "QQLogin",
            parameter: ["code": code],
            credential: nil,
            common: webLoginCommon(loginType: 2)
        )
        let credentialData = dictionary(envelope["data"]) ?? [:]
        try ensureActiveLogin(token: loginToken, generation: generation)
        guard let newCredential = QQMusicCredential(response: credentialData) else {
            throw MusicServiceError.requestFailed("QQ 扫码成功，但 QQ 音乐未返回登录凭据")
        }

        return try await completeAuthorization(
            newCredential,
            loginToken: loginToken,
            generation: generation
        )
    }

    private func finishWeChatAuthorization(
        code: String,
        loginToken: String,
        generation: Int
    ) async throws -> MusicLoginState {
        try Task.checkCancellation()
        try ensureActiveLogin(token: loginToken, generation: generation)
        let envelope = try await postMusicU(
            requestKey: "req",
            module: "music.login.LoginServer",
            method: "Login",
            parameter: [
                "code": code,
                "strAppid": "wx48db31d50e334801",
            ],
            credential: nil,
            common: webLoginCommon(loginType: 1)
        )
        try ensureActiveLogin(token: loginToken, generation: generation)
        let credentialData = dictionary(envelope["data"]) ?? [:]
        guard let newCredential = QQMusicCredential(response: credentialData) else {
            throw MusicServiceError.requestFailed("微信扫码成功，但 QQ 音乐未返回登录凭据")
        }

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
            try await persistCredential(newCredential)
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
        guard generation == authorizationGeneration else { throw CancellationError() }
    }

    private func ensureActiveLogin(token: String, generation: Int) throws {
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
                try await invalidateCredential(ifRevision: expectedRevision)
            }
            throw MusicServiceError.loginExpired
        }
        if let expectedRevision, expectedRevision != credentialRevision {
            throw CancellationError()
        }
        guard code == 0 else {
            throw MusicServiceError.requestFailed(message(in: root) ?? "QQ 音乐账号信息读取失败（\(code)）")
        }
        guard let data = dictionary(root["data"]),
              let creator = dictionary(data["creator"]) else { return nil }

        let userID = string(creator["musicid"])
            ?? string(creator["uin"])
            ?? current.musicID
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

    // MARK: - musicu transport

    private func postMusicU(
        requestKey: String,
        module: String,
        method: String,
        parameter: [String: Any],
        credential current: QQMusicCredential?,
        common: [String: Any]? = nil,
        compatibilityFallbackCodes: Set<Int> = [],
        credentialRevision expectedRevision: UInt64? = nil
    ) async throws -> [String: Any] {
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

        var request = URLRequest(url: Self.musicUURL)
        request.httpMethod = "POST"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.webOrigin + "/", forHTTPHeaderField: "Referer")
        request.setValue(Self.webOrigin, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let current {
            request.setValue(credentialCookieHeader(current), forHTTPHeaderField: "Cookie")
        }
        request.httpBody = payload

        let (data, response) = try await perform(request)
        guard (200..<300).contains(response.statusCode) else {
            throw MusicServiceError.requestFailed("QQ 音乐请求失败（HTTP \(response.statusCode)）")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = dictionary(object) else {
            throw MusicServiceError.invalidResponse
        }
        if let topCode = int(root["code"]), topCode != 0 {
            if current == nil, compatibilityFallbackCodes.contains(topCode) {
                throw QQMusicCompatibilityError.unsupported(code: topCode)
            }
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
            if current == nil, compatibilityFallbackCodes.contains(code) {
                throw QQMusicCompatibilityError.unsupported(code: code)
            }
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
        return envelope
    }

    private func throwBusinessError(
        code: Int,
        payload: [String: Any],
        hadCredential: Bool,
        expectedRevision: UInt64?
    ) async throws -> Never {
        let detail = message(in: payload)
        switch code {
        case 1000, 104400, 104401:
            if hadCredential {
                _ = try? await invalidateCredential(ifRevision: expectedRevision)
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
            throw playbackError(code: code)
        default:
            throw MusicServiceError.requestFailed(
                detail?.isEmpty == false ? detail! : "QQ 音乐接口返回错误（\(code)）"
            )
        }
    }

    private func appCommon(credential current: QQMusicCredential?) -> [String: Any] {
        var value: [String: Any] = [
            "cv": 14_030_008,
            "v": 14_030_008,
            "ct": 11,
            "tmeAppID": "qqmusic",
            "format": "json",
            "inCharset": "utf-8",
            "outCharset": "utf-8",
            "uid": "0",
        ]
        if let current {
            value["uid"] = current.musicID
            value["qq"] = current.musicID
            value["authst"] = current.musicKey
            value["tmeLoginType"] = current.loginType
            value["loginUin"] = current.musicID
        }
        return value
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

    private func playbackCommon(credential current: QQMusicCredential?) -> [String: Any] {
        var value: [String: Any] = [
            "uin": current?.musicID ?? "0",
            "format": "json",
            "ct": current == nil ? 24 : 19,
            "cv": 0,
        ]
        if let current {
            value["authst"] = current.musicKey
        }
        return value
    }

    private func webLoginCommon(loginType: Int) -> [String: Any] {
        [
            "g_tk": 5381,
            "platform": "yqq",
            "ct": 24,
            "cv": 0,
            "format": "json",
            "inCharset": "utf-8",
            "outCharset": "utf-8",
            "notice": 0,
            "needNewCode": 1,
            "tmeAppID": "qqmusic",
            "tmeLoginType": String(loginType),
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

    private func persistCredential(_ value: QQMusicCredential) async throws {
        do {
            try await KeychainSessionStore.shared.save(value.storedValues, for: .qq)
        } catch {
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
            try? await KeychainSessionStore.shared.save(previous.storedValues, for: .qq)
        } else {
            try? await KeychainSessionStore.shared.delete(for: .qq)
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
            try await KeychainSessionStore.shared.delete(for: .qq)
        } catch {
            if credentialRevision == invalidatedRevision {
                await MusicSessionEventBus.shared.sessionExpired(for: .qq)
            }
            throw MusicServiceError.requestFailed("无法清除已失效的 QQ 音乐登录信息：\(error.localizedDescription)")
        }
        if credentialRevision == invalidatedRevision {
            await MusicSessionEventBus.shared.sessionExpired(for: .qq)
        }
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
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { result, item in
            guard let key = item.key as? String else { return }
            result[key] = String(describing: item.value)
        }
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).reduce(into: [:]) {
            $0[$1.name] = $1.value
        }
    }

    private func credentialCookieHeader(_ value: QQMusicCredential) -> String {
        var cookies = [
            "uin": value.musicID,
            "qqmusic_uin": value.musicID,
            "qqmusic_key": value.musicKey,
            "qm_keyst": value.musicKey,
            "tmeLoginType": String(value.loginType),
        ]
        if value.loginType == 1 { cookies["wxuin"] = value.musicID }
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
            let decodedTrimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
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
        String(Int.random(in: 10_000_000...99_999_999))
    }

    private func playbackFileNames(for playbackID: String) -> [String] {
        [
            "M800\(playbackID)\(playbackID).mp3",
            "M500\(playbackID)\(playbackID).mp3",
            "C400\(playbackID)\(playbackID).m4a",
        ]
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
        for key in ["sip", "thirdip"] {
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

    private func playbackError(code: Int) -> MusicServiceError {
        switch code {
        case 104003:
            .requestFailed("当前 QQ 音乐账号没有这首歌的播放权限")
        case 104004:
            .requestFailed("QQ 音乐未能获取这首歌的播放凭据，请稍后重试")
        case 104013:
            .requestFailed("QQ 音乐限制了当前设备播放这首歌")
        default:
            .streamUnavailable
        }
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
    let musicID: String
    let musicKey: String
    let loginType: Int
    let values: [String: String]

    init?(response: [String: Any]) {
        let allowedKeys: Set<String> = [
            "openid", "refresh_token", "access_token", "expired_at", "musicid", "musickey",
            "unionid", "str_musicid", "refresh_key", "musickeyCreateTime", "keyExpiresIn",
            "first_login", "bindAccountType", "needRefreshKeyIn", "encryptUin", "loginType",
        ]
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
        guard let created = Int64(values["musickeyCreateTime"] ?? ""),
              let lifetime = Int64(values["keyExpiresIn"] ?? ""),
              created > 0, lifetime > 0 else { return false }
        return Int64(Date().timeIntervalSince1970) >= created + lifetime
    }
}

nonisolated private enum QQMusicCompatibilityError: Error, Sendable {
    case unsupported(code: Int)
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
