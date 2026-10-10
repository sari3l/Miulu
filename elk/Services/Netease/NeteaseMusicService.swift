import Foundation

/// Direct, source-isolated NetEase Web API client.
///
/// The URL session does not own a cookie store. The actor merges cookies from
/// every response. Only jars containing the authenticated MUSIC_U credential
/// are persisted, exclusively through the source-specific Keychain entry.
actor NeteaseMusicService: MusicSourceService, MusicAccountPlaylistMutationService, MusicHomeRecommendationService,
    MusicRadioService, MusicCategorizedSearchSourceService,
    MusicSearchSuggestionSourceService, MusicPublicPlaylistSourceService, MusicCatalogDetailService,
    MusicDiscoverySourceService, CatalogSnapshotContextProviding
{
    static let shared = NeteaseMusicService()

    nonisolated let source: CatalogSource = .netease
    nonisolated let supportedLoginMethods: [MusicLoginMethod] = [.serviceApp]

    nonisolated private static let webOrigin = "https://music.163.com"
    nonisolated private static let eapiOrigin = "https://interface.music.163.com"
    nonisolated private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"
    nonisolated private static let artistArtworkLookupLimit = 4
    nonisolated private static let artistArtworkLookupConcurrency = 2

    private let session: URLSession
    private var cookieJar: [String: String] = [:]
    private var needsCookiePersistence = false
    private var didLoadStoredSession = false
    private var sessionLoadTask: Task<[String: String], Error>?
    private var sessionRevision = 0
    private var needsAccountValidation = false
    private var activeLoginToken: String?
    private var playlistMutationOwner: (sessionID: String, accountID: String)?
    // Keep only successful stable-ID matches. Missing artwork is deliberately
    // uncached so a later search can retry the optional enrichment request.
    private let artistArtworkURLCache: NSCache<NSNumber, NSString> = {
        let cache = NSCache<NSNumber, NSString>()
        cache.countLimit = 512
        return cache
    }()
    private var artistArtworkLookupOffset = 0
    private var detailSnapshotCredential: String?
    private var detailSnapshotSession = UUID()
    private let detailSnapshots = CatalogSnapshotLoader<String, [MusicTrackSnapshot]>(
        maximumCost: 10_000, cost: { $0.count }
    )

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

    func artistContent(id: String, page: Int, limit: Int) async throws -> MusicArtistContent {
        try Task.checkCancellation()
        guard let artistID = positiveInt64(id) else { throw MusicServiceError.sourceUnavailable }
        let pageSize = min(max(limit, 1), 100)
        let requestedPage = max(page, 1)
        let (offset, overflow) = (requestedPage - 1).multipliedReportingOverflow(by: pageSize)
        guard !overflow else { throw MusicServiceError.invalidResponse }
        let revision = sessionRevision
        let context = detailSessionID()
        // The hot-song endpoint returns the complete set, whereas albums are
        // genuinely paged. Reuse the former and start both independent reads.
        async let allTracks = artistHotTracks(id: artistID, revision: revision, context: context)
        async let albumPage = artistAlbumPage(id: artistID, page: requestedPage,
                                              limit: pageSize, offset: offset, revision: revision, context: context)
        let (all, albums) = try await (allTracks, albumPage)
        try Task.checkCancellation()
        guard sessionRevision == revision, detailSessionID() == context else { throw CancellationError() }
        let tracks = Array(all.dropFirst(offset).prefix(pageSize))
        return MusicArtistContent(
            tracks: MusicCatalogPage(items: tracks, page: requestedPage, pageSize: pageSize,
                                     totalCount: all.count, hasMore: offset < all.count && tracks.count < all.count - offset),
            albums: albums
        )
    }

    private func artistHotTracks(id: Int64, revision: Int, context: UUID) async throws -> [MusicTrackSnapshot] {
        try await detailSnapshots.value(for: "artist:\(id):\(revision):\(context)") {
            try await self.loadArtistHotTracks(id: id, revision: revision, context: context)
        }
    }

    private func loadArtistHotTracks(id: Int64, revision: Int, context: UUID) async throws -> [MusicTrackSnapshot] {
        guard sessionRevision == revision, detailSessionID() == context else { throw CancellationError() }
        let data = try await weapi(path: "/v1/artist/\(id)", payload: [:])
        let response: NeteaseArtistDetailResponse = try await decodeBusinessResponse(data, authenticatedRequest: false)
        try Task.checkCancellation()
        guard sessionRevision == revision, detailSessionID() == context else { throw CancellationError() }
        return (response.hotSongs ?? []).compactMap(catalogTrack(from:))
    }

    private func artistAlbumPage(id: Int64, page: Int, limit: Int, offset: Int,
                                 revision: Int, context: UUID) async throws -> MusicCatalogPage<MusicAlbumSnapshot> {
        guard sessionRevision == revision, detailSessionID() == context else { throw CancellationError() }
        let data = try await weapi(path: "/artist/albums/\(id)", payload: ["limit": limit, "offset": offset, "total": true])
        let response: NeteaseArtistAlbumsResponse = try await decodeBusinessResponse(data, authenticatedRequest: false)
        try Task.checkCancellation()
        guard sessionRevision == revision, detailSessionID() == context else { throw CancellationError() }
        return MusicCatalogPage(items: (response.hotAlbums ?? []).compactMap(catalogAlbum(from:)),
                                page: page, pageSize: limit, totalCount: nil, hasMore: response.more ?? false)
    }

    // A QR login or initial restore can replace MUSIC_U without advancing the
    // operation revision. Use a disposable identifier so cache keys never retain
    // credentials and an anonymous response cannot cross that transition.
    func catalogSnapshotContextID() -> String {
        "\(sessionRevision):\(detailSessionID())"
    }

    private func detailSessionID() -> UUID {
        let credential = cookieJar["MUSIC_U"]
        if credential != detailSnapshotCredential {
            detailSnapshotCredential = credential
            detailSnapshotSession = UUID()
        }
        return detailSnapshotSession
    }

    func artistTracks(id: String, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        try Task.checkCancellation()
        guard let artistID = positiveInt64(id) else { throw MusicServiceError.sourceUnavailable }
        let pageSize = min(max(limit, 1), 100)
        let requestedPage = max(page, 1)
        let (offset, overflow) = (requestedPage - 1).multipliedReportingOverflow(by: pageSize)
        guard !overflow else { throw MusicServiceError.invalidResponse }
        let data = try await weapi(path: "/v1/artist/songs", payload: [
            "id": artistID, "order": "hot", "limit": pageSize, "offset": offset,
            "work_type": 1, "private_cloud": "true",
        ])
        let response: NeteaseArtistSongsResponse = try await decodeBusinessResponse(data, authenticatedRequest: false)
        guard let songs = response.songs else { throw MusicServiceError.invalidResponse }
        return MusicCatalogPage(items: songs.compactMap(catalogTrack(from:)), page: requestedPage,
                                pageSize: pageSize, totalCount: response.total,
                                hasMore: response.more ?? (songs.count == pageSize))
    }

    func albumTracks(id: String, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        try Task.checkCancellation()
        guard let albumID = positiveInt64(id) else { throw MusicServiceError.sourceUnavailable }
        let pageSize = min(max(limit, 1), 100)
        let requestedPage = max(page, 1)
        let (offset, overflow) = (requestedPage - 1).multipliedReportingOverflow(by: pageSize)
        guard !overflow else { throw MusicServiceError.invalidResponse }
        let revision = sessionRevision
        let context = detailSessionID()
        let all = try await detailSnapshots.value(for: "album:\(albumID):\(revision):\(context)") {
            try await self.loadAlbumTracks(id: albumID, revision: revision, context: context)
        }
        try Task.checkCancellation()
        guard sessionRevision == revision, detailSessionID() == context else { throw CancellationError() }
        let items = Array(all.dropFirst(offset).prefix(pageSize))
        return MusicCatalogPage(items: items, page: requestedPage, pageSize: pageSize,
                                totalCount: all.count, hasMore: offset < all.count && items.count < all.count - offset)
    }

    private func loadAlbumTracks(id: Int64, revision: Int, context: UUID) async throws -> [MusicTrackSnapshot] {
        guard sessionRevision == revision, detailSessionID() == context else { throw CancellationError() }
        let data = try await weapi(path: "/v1/album/\(id)", payload: [:])
        let response: NeteaseAlbumDetailResponse = try await decodeBusinessResponse(data, authenticatedRequest: false)
        try Task.checkCancellation()
        guard sessionRevision == revision, detailSessionID() == context else { throw CancellationError() }
        return (response.songs ?? []).compactMap(catalogTrack(from:))
    }

    func clearDetailCache() async { await detailSnapshots.clear() }

    func clearArtworkCache() {
        artistArtworkURLCache.removeAllObjects()
        artistArtworkLookupOffset = 0
    }

    func restoreAccount() async -> MusicSourceAccount? {
        guard !Task.isCancelled else { return nil }
        do {
            try await loadStoredSessionIfNeeded()
            guard cookieJar["MUSIC_U"]?.isEmpty == false else {
                needsAccountValidation = false
                return nil
            }
            let revision = sessionRevision
            let account = try await fetchAccount()
            guard revision == sessionRevision else { return nil }
            needsAccountValidation = false
            return account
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
        try? await logout(scope: .thisDevice)
    }

    func logout(scope: MusicAccountLogoutScope) async throws {
        activeLoginToken = nil
        sessionRevision &+= 1
        let logoutRevision = sessionRevision
        // Both devices may use the same server session. Device-local logout must
        // not call /logout and revoke the session still used by the other device.
        try await KeychainSessionStore.shared.signOut(
            for: .netease, everywhere: scope == .allDevices, mutationRevision: UInt64(logoutRevision)
        )
        guard logoutRevision == sessionRevision else { throw CancellationError() }
        cookieJar.removeAll(keepingCapacity: false)
        needsCookiePersistence = false
        didLoadStoredSession = true
        sessionLoadTask = nil
    }

    func reloadStoredSession() async throws -> Bool {
        let previousRevision = sessionRevision
        let needsReload = try await KeychainSessionStore.shared.needsReconciliation(
            for: .netease, currentSession: hasAuthenticatedSession ? cookieJar : nil
        )
        guard sessionRevision == previousRevision else { throw CancellationError() }
        guard needsReload else { return needsAccountValidation }
        sessionRevision &+= 1
        let revision = sessionRevision
        let stored = try await KeychainSessionStore.shared.load(
            for: .netease, mutationRevision: UInt64(revision)
        ) ?? [:]
        guard sessionRevision == revision else { throw CancellationError() }
        let changed = stored != cookieJar
        needsAccountValidation = needsAccountValidation || changed
        cookieJar = stored
        needsCookiePersistence = false
        didLoadStoredSession = true
        sessionLoadTask = nil
        return needsAccountValidation
    }

    func search(
        _ query: String,
        page: Int,
        limit: Int
    ) async throws -> [MusicTrackSnapshot] {
        try Task.checkCancellation()
        let keywords = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keywords.isEmpty else { return [] }
        let requestedPage = max(page, 1)
        try await loadStoredSessionForPublicRequest()

        let wasAuthenticated = hasAuthenticatedSession
        do {
            return try await performSearch(keywords, page: requestedPage, limit: limit)
        } catch MusicServiceError.loginExpired where wasAuthenticated {
            // Search is public. If a formerly valid account expired, retry the
            // current request once after dropping MUSIC_U instead of making the
            // user repeat the search.
            return try await performSearch(keywords, page: requestedPage, limit: limit)
        }
    }

    func searchSuggestions(
        _ query: String,
        limit: Int
    ) async throws -> [MusicSearchSuggestion] {
        try Task.checkCancellation()
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return [] }
        try await loadStoredSessionForPublicRequest()

        let wasAuthenticated = hasAuthenticatedSession
        do {
            return try await performSearchSuggestions(keyword, limit: limit)
        } catch MusicServiceError.loginExpired where wasAuthenticated {
            return try await performSearchSuggestions(keyword, limit: limit)
        }
    }

    private func performSearchSuggestions(
        _ keyword: String,
        limit: Int
    ) async throws -> [MusicSearchSuggestion] {
        let requestRevision = sessionRevision
        let wasAuthenticated = hasAuthenticatedSession
        async let relatedKeywords = searchKeywordSuggestionsIfAvailable(
            keyword,
            authenticatedRequest: wasAuthenticated
        )
        let data = try await weapi(
            path: "/search/suggest/web",
            payload: ["s": keyword]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseSearchSuggestionResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: wasAuthenticated
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }

        let result = response.result
        let order = result?.order ?? ["artists", "songs", "albums", "playlists"]
        var suggestions = try await relatedKeywords
        for category in order {
            switch category {
            case "artists":
                suggestions.append(contentsOf: (result?.artists ?? []).compactMap {
                    guard let artist = catalogArtist(from: $0) else { return nil }
                    return MusicSearchSuggestion(
                        source: .netease,
                        providerID: artist.providerID,
                        query: artist.name,
                        detail: nil,
                        kind: .artist,
                        artworkReference: artist.artworkURL,
                        artworkSeed: artist.providerID
                    )
                })
            case "songs":
                suggestions.append(contentsOf: (result?.songs ?? []).compactMap {
                    searchSuggestion(from: $0)
                })
            case "albums":
                suggestions.append(contentsOf: (result?.albums ?? []).compactMap {
                    guard let album = catalogAlbum(from: $0) else { return nil }
                    return MusicSearchSuggestion(
                        source: .netease,
                        providerID: album.providerID,
                        query: album.title,
                        detail: album.artistNames.joined(separator: " / "),
                        kind: .album,
                        artworkReference: album.artworkURL,
                        artworkSeed: album.providerID
                    )
                })
            case "playlists":
                suggestions.append(contentsOf: (result?.playlists ?? []).compactMap {
                    searchSuggestion(from: $0)
                })
            default:
                continue
            }
        }
        if let musicVideo = (result?.songs ?? []).lazy.compactMap(
            musicVideoSuggestion(from:)
        ).first {
            suggestions.append(musicVideo)
        }
        return MusicSearchSuggestion.limited(suggestions, to: limit)
    }

    private func searchKeywordSuggestionsIfAvailable(
        _ keyword: String,
        authenticatedRequest: Bool
    ) async throws -> [MusicSearchSuggestion] {
        do {
            let requestRevision = sessionRevision
            let data = try await weapi(
                path: "/search/suggest/keyword",
                payload: ["s": keyword]
            )
            guard requestRevision == sessionRevision else { throw CancellationError() }
            let response: NeteaseSearchKeywordSuggestionResponse = try await decodeBusinessResponse(
                data,
                authenticatedRequest: authenticatedRequest
            )
            guard requestRevision == sessionRevision else { throw CancellationError() }
            return (response.result?.allMatches ?? []).prefix(3).map { match in
                MusicSearchSuggestion(
                    source: .netease,
                    providerID: "keyword:\(match.keyword)",
                    query: match.keyword,
                    detail: nil,
                    kind: .keyword,
                    artworkReference: nil,
                    artworkSeed: nil
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return []
        }
    }

    private func searchSuggestion(
        from song: NeteaseSuggestionSong
    ) -> MusicSearchSuggestion? {
        let title = cleanText(song.name)
        guard song.id > 0, !title.isEmpty else { return nil }
        let artists = song.artists
            .map { cleanText($0.name) }
            .filter { !$0.isEmpty }
        return MusicSearchSuggestion(
            source: .netease,
            providerID: String(song.id),
            query: title,
            detail: artists.joined(separator: " / "),
            kind: .track,
            artworkReference: secureURLString(song.album?.pictureURL)
                ?? NeteaseCrypto.artworkURL(pictureID: song.album?.pictureID),
            artworkSeed: String(song.id)
        )
    }

    private func searchSuggestion(
        from playlist: NeteaseSuggestionPlaylist
    ) -> MusicSearchSuggestion? {
        let title = cleanText(playlist.name)
        guard playlist.id > 0, !title.isEmpty else { return nil }
        return MusicSearchSuggestion(
            source: .netease,
            providerID: String(playlist.id),
            query: title,
            detail: nil,
            kind: .playlist,
            artworkReference: secureURLString(playlist.artworkURL),
            artworkSeed: String(playlist.id)
        )
    }

    private func musicVideoSuggestion(
        from song: NeteaseSuggestionSong
    ) -> MusicSearchSuggestion? {
        guard let musicVideoID = song.musicVideoID, musicVideoID > 0 else { return nil }
        let title = cleanText(song.name)
        guard !title.isEmpty else { return nil }
        let artists = song.artists
            .map { cleanText($0.name) }
            .filter { !$0.isEmpty }
        return MusicSearchSuggestion(
            source: .netease,
            providerID: String(musicVideoID),
            query: title,
            detail: artists.joined(separator: " / "),
            kind: .musicVideo,
            artworkReference: secureURLString(song.album?.pictureURL)
                ?? NeteaseCrypto.artworkURL(pictureID: song.album?.pictureID),
            artworkSeed: String(musicVideoID)
        )
    }

    func categorizedSearch(
        _ query: String,
        page: Int,
        limit: Int
    ) async throws -> MusicCategorizedSearchResults {
        try Task.checkCancellation()
        let keywords = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keywords.isEmpty else {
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
        try await loadStoredSessionForPublicRequest()

        let wasAuthenticated = hasAuthenticatedSession
        let requestRevision = sessionRevision
        do {
            return try await performCategorizedSearch(
                keywords,
                page: requestedPage,
                limit: limit
            )
        } catch MusicServiceError.loginExpired where wasAuthenticated {
            // All three search categories are public. Match `search` by
            // retrying once anonymously after an expired optional account is
            // removed by `decodeBusinessResponse`.
            return try await performCategorizedSearch(
                keywords,
                page: requestedPage,
                limit: limit
            )
        } catch is CancellationError where !Task.isCancelled
            && wasAuthenticated
            && sessionRevision != requestRevision {
            // One concurrent category may expire the optional account while
            // another still carries the old revision. Retry the public search
            // anonymously instead of exposing that internal stale revision as
            // a user cancellation.
            return try await performCategorizedSearch(
                keywords,
                page: requestedPage,
                limit: limit
            )
        }
    }

    private func performCategorizedSearch(
        _ keywords: String,
        page: Int,
        limit: Int
    ) async throws -> MusicCategorizedSearchResults {
        let requestRevision = sessionRevision
        let pageSize = min(max(limit, 1), 50)
        // Keep the song path identical to ordinary search while leaving artist
        // artwork enrichment to the independent, provider-ranked artist page.
        // Each mapper preserves its upstream array order; cross-category
        // relevance is handled by the caller.
        async let tracks = performSearch(
            keywords,
            page: page,
            limit: pageSize,
            enrichArtistArtwork: false
        )
        async let artists = optionalArtistSearch(
            keywords,
            page: page,
            limit: pageSize,
            requestRevision: requestRevision
        )
        async let albums = optionalAlbumSearch(
            keywords,
            page: page,
            limit: pageSize,
            requestRevision: requestRevision
        )
        let results = try await (tracks, artists, albums)
        guard requestRevision == sessionRevision else { throw CancellationError() }
        return MusicCategorizedSearchResults(
            tracks: results.0,
            artists: results.1,
            albums: results.2,
            trackHasMore: results.0.count >= pageSize,
            artistHasMore: results.1.map { $0.count >= pageSize },
            albumHasMore: results.2.map { $0.count >= pageSize }
        )
    }

    private func optionalArtistSearch(
        _ keywords: String,
        page: Int,
        limit: Int,
        requestRevision: Int
    ) async throws -> [MusicArtistSnapshot]? {
        do {
            return try await performArtistSearch(
                keywords,
                page: page,
                limit: limit,
                requestRevision: requestRevision
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch MusicServiceError.loginExpired {
            throw MusicServiceError.loginExpired
        } catch {
            // A category endpoint is optional for the combined surface. `nil`
            // lets the caller derive artists from valid song results.
            return nil
        }
    }

    private func performArtistSearch(
        _ keywords: String,
        page: Int,
        limit: Int,
        requestRevision: Int
    ) async throws -> [MusicArtistSnapshot] {
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let wasAuthenticated = hasAuthenticatedSession
        let data = try await eapi(
            path: "/cloudsearch/pc",
            payload: [
                "s": keywords,
                "type": 100,
                "limit": limit,
                "offset": (page - 1) * limit,
                "total": true,
            ]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseArtistSearchResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: wasAuthenticated
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        return (response.result?.artists ?? []).compactMap(catalogArtist(from:))
    }

    private func optionalAlbumSearch(
        _ keywords: String,
        page: Int,
        limit: Int,
        requestRevision: Int
    ) async throws -> [MusicAlbumSnapshot]? {
        do {
            return try await performAlbumSearch(
                keywords,
                page: page,
                limit: limit,
                requestRevision: requestRevision
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch MusicServiceError.loginExpired {
            throw MusicServiceError.loginExpired
        } catch {
            // Preserve valid songs and artists when album search is
            // temporarily unavailable. A successful empty response remains
            // `[]`, which is distinct from this fallback signal.
            return nil
        }
    }

    private func performAlbumSearch(
        _ keywords: String,
        page: Int,
        limit: Int,
        requestRevision: Int
    ) async throws -> [MusicAlbumSnapshot] {
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let wasAuthenticated = hasAuthenticatedSession
        let data = try await eapi(
            path: "/cloudsearch/pc",
            payload: [
                "s": keywords,
                "type": 10,
                "limit": limit,
                "offset": (page - 1) * limit,
                "total": true,
            ]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseAlbumSearchResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: wasAuthenticated
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        return (response.result?.albums ?? []).compactMap(catalogAlbum(from:))
    }

    private func performSearch(
        _ keywords: String,
        page: Int,
        limit: Int,
        enrichArtistArtwork: Bool = true
    ) async throws -> [MusicTrackSnapshot] {
        let pageSize = min(max(limit, 1), 50)
        let requestRevision = sessionRevision
        let wasAuthenticated = hasAuthenticatedSession
        let data = try await eapi(
            path: "/cloudsearch/pc",
            payload: [
                "s": keywords,
                "type": 1,
                "limit": pageSize,
                "offset": (page - 1) * pageSize,
                "total": true,
            ]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseSearchResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: wasAuthenticated
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let songs = response.result?.songs ?? []
        var artistArtworkByID: [Int64: String] = [:]
        for song in songs {
            for artist in song.artists where artist.id > 0 {
                if let artwork = secureURLString(artist.pictureURL)
                    ?? secureURLString(artist.squarePictureURL) {
                    cacheArtistArtworkURL(artwork, for: artist.id)
                    artistArtworkByID[artist.id] = artwork
                } else if let artwork = cachedArtistArtworkURL(for: artist.id) {
                    artistArtworkByID[artist.id] = artwork
                }
            }
        }
        let hasMissingStableArtwork = songs.contains { song in
            song.artists.contains {
                $0.id > 0 && artistArtworkByID[$0.id] == nil
            }
        }
        if enrichArtistArtwork, page == 1, hasMissingStableArtwork {
            let queryArtworkByID = try await fetchArtistArtworkIndex(
                keywords: keywords,
                requestRevision: requestRevision
            )
            artistArtworkByID.merge(queryArtworkByID) { _, enriched in enriched }
            cacheArtistArtworkURLs(queryArtworkByID)
        }
        if enrichArtistArtwork {
            let missingArtists = missingArtistArtworkLookups(
                in: songs,
                artworkByID: artistArtworkByID,
                limit: Self.artistArtworkLookupLimit
            )
            let retryArtworkByID = try await fetchArtistArtworkIndex(
                for: missingArtists,
                requestRevision: requestRevision
            )
            artistArtworkByID.merge(retryArtworkByID) { _, enriched in enriched }
            cacheArtistArtworkURLs(retryArtworkByID)
        }

        let tracks = songs.map {
            catalogTrack(from: $0, artistArtworkByID: artistArtworkByID)
        }
        CatalogResponseDiagnostics.mappedSearch(
            source: .netease,
            page: page,
            tracks: tracks
        )
        return tracks
    }

    /// Song search intentionally returns lightweight artist records. Enrich
    /// those stable provider IDs through NetEase's public artist search so UI
    /// surfaces can render a real portrait instead of borrowing album artwork.
    /// Artwork bytes themselves are cached by `RemoteArtworkCache`.
    private func fetchArtistArtworkIndex(
        keywords: String,
        requestRevision: Int
    ) async throws -> [Int64: String] {
        do {
            let data = try await eapi(
                path: "/cloudsearch/pc",
                payload: [
                    "s": keywords,
                    "type": 100,
                    "limit": 30,
                    "offset": 0,
                    "total": true,
                ]
            )
            guard requestRevision == sessionRevision else { throw CancellationError() }
            let response: NeteaseArtistSearchResponse = try await decodeBusinessResponse(data)
            guard requestRevision == sessionRevision else { throw CancellationError() }
            var artworkByID: [Int64: String] = [:]
            for artist in response.result?.artists ?? [] where artist.id > 0 {
                guard let artwork = secureURLString(artist.pictureURL)
                    ?? secureURLString(artist.squarePictureURL)
                else { continue }
                artworkByID[artist.id] = artwork
                cacheArtistArtworkURL(artwork, for: artist.id)
            }
            return artworkByID
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Artist artwork is optional enrichment. A transient failure must
            // not hide otherwise valid song results.
            return [:]
        }
    }

    private func missingArtistArtworkLookups(
        in songs: [NeteaseSearchSong],
        artworkByID: [Int64: String],
        limit: Int
    ) -> [NeteaseArtistArtworkLookup] {
        guard limit > 0 else { return [] }
        var seen: Set<Int64> = []
        var lookups: [NeteaseArtistArtworkLookup] = []
        for song in songs {
            for artist in song.artists
            where artist.id > 0 && artworkByID[artist.id] == nil {
                let name = cleanText(artist.name)
                guard !name.isEmpty, seen.insert(artist.id).inserted else { continue }
                lookups.append(NeteaseArtistArtworkLookup(id: artist.id, name: name))
            }
        }
        guard lookups.count > limit else {
            artistArtworkLookupOffset = 0
            return lookups
        }

        // Rotate the bounded retry window so permanently missing early artists
        // cannot starve later collaborators on repeated searches.
        let start = artistArtworkLookupOffset % lookups.count
        let selected = (0..<limit).map { lookups[(start + $0) % lookups.count] }
        artistArtworkLookupOffset = (start + limit) % lookups.count
        return selected
    }

    private func fetchArtistArtworkIndex(
        for lookups: [NeteaseArtistArtworkLookup],
        requestRevision: Int
    ) async throws -> [Int64: String] {
        guard !lookups.isEmpty else { return [:] }
        return try await withThrowingTaskGroup(
            of: NeteaseArtistArtworkMatch?.self,
            returning: [Int64: String].self
        ) { group in
            var remainingLookups = lookups.makeIterator()

            func addNextLookup() {
                guard let lookup = remainingLookups.next() else { return }
                group.addTask { [self] in
                    try await fetchArtistArtwork(
                        for: lookup,
                        requestRevision: requestRevision
                    )
                }
            }

            for _ in 0..<min(Self.artistArtworkLookupConcurrency, lookups.count) {
                addNextLookup()
            }

            var artworkByID: [Int64: String] = [:]
            while let match = try await group.next() {
                if let match {
                    artworkByID[match.id] = match.artworkURL
                }
                addNextLookup()
            }
            guard requestRevision == sessionRevision else { throw CancellationError() }
            return artworkByID
        }
    }

    private func fetchArtistArtwork(
        for lookup: NeteaseArtistArtworkLookup,
        requestRevision: Int
    ) async throws -> NeteaseArtistArtworkMatch? {
        do {
            let data = try await eapi(
                path: "/cloudsearch/pc",
                payload: [
                    "s": lookup.name,
                    "type": 100,
                    "limit": 30,
                    "offset": 0,
                    "total": false,
                ]
            )
            guard requestRevision == sessionRevision else { throw CancellationError() }
            let response: NeteaseArtistSearchResponse = try await decodeBusinessResponse(data)
            guard requestRevision == sessionRevision else { throw CancellationError() }
            guard let artist = response.result?.artists?.first(where: { $0.id == lookup.id }),
                  let artwork = secureURLString(artist.pictureURL)
                    ?? secureURLString(artist.squarePictureURL)
            else {
                return nil
            }
            cacheArtistArtworkURL(artwork, for: lookup.id)
            return NeteaseArtistArtworkMatch(id: lookup.id, artworkURL: artwork)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Per-artist artwork is optional; keep the valid songs and leave
            // this positive-ID miss available for a later retry.
            return nil
        }
    }

    private func cachedArtistArtworkURL(for id: Int64) -> String? {
        artistArtworkURLCache.object(forKey: NSNumber(value: id)) as String?
    }

    private func cacheArtistArtworkURL(_ artworkURL: String, for id: Int64) {
        guard id > 0 else { return }
        artistArtworkURLCache.setObject(
            artworkURL as NSString,
            forKey: NSNumber(value: id)
        )
    }

    private func cacheArtistArtworkURLs(_ artworkByID: [Int64: String]) {
        for (id, artworkURL) in artworkByID {
            cacheArtistArtworkURL(artworkURL, for: id)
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
            return try await requestAvailableStreamURL(
                id: request.playbackID,
                expectedDuration: request.duration
            )
        } catch MusicServiceError.loginExpired where wasAuthenticated {
            // Playback is also public for non-restricted tracks. Expire the
            // stale account, then retry the official channel anonymously once.
            return try await requestAvailableStreamURL(
                id: request.playbackID,
                expectedDuration: request.duration
            )
        }
    }

    func lyrics(for request: CatalogLyricsRequest) async throws -> SourceLyrics {
        try Task.checkCancellation()
        guard request.source == .netease else {
            throw MusicServiceError.sourceUnavailable
        }
        let lyricID = request.lyricID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawID = (lyricID?.isEmpty == false ? lyricID! : request.playbackID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = Int64(rawID), id > 0 else {
            throw MusicServiceError.sourceUnavailable
        }
        try await loadStoredSessionForPublicRequest()

        let wasAuthenticated = hasAuthenticatedSession
        do {
            return try await requestOfficialLyrics(id: id)
        } catch MusicServiceError.loginExpired where wasAuthenticated {
            // Lyrics are public. A stale optional account must not prevent an
            // anonymous request from reaching the official lyric endpoint.
            return try await requestOfficialLyrics(id: id)
        }
    }

    func playlists(for account: MusicSourceAccount) async throws -> [MusicPlaylistSnapshot] {
        try Task.checkCancellation()
        guard account.source == .netease else {
            throw MusicServiceError.sourceUnavailable
        }
        let rawAccountID = account.userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let accountID = Int64(rawAccountID), accountID > 0 else {
            throw MusicServiceError.loginRequired
        }
        try await requireAuthenticatedSession()

        let requestRevision = sessionRevision
        let data = try await weapi(
            path: "/user/playlist",
            payload: [
                "uid": accountID,
                "limit": 2_000,
                "offset": 0,
                "includeVideo": true,
            ]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseAccountPlaylistsResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: true
        )
        // This is an authoritative account snapshot: missing/null payloads or
        // unrecognized business status must not look like a cleared account.
        guard businessCode(in: data) == 200 else { throw MusicServiceError.invalidResponse }
        return try response.playlist.map { playlist in
            guard let id = playlist.id, id > 0 else { throw MusicServiceError.invalidResponse }
            let ownerID = playlist.creator?.userID.map(String.init) ?? ""
            let subtitle = cleanText(playlist.creator?.nickname)
            return MusicPlaylistSnapshot(
                source: .netease,
                externalID: String(id),
                mutationID: String(id),
                title: cleanText(playlist.name),
                subtitle: subtitle,
                artworkURL: secureURLString(playlist.pictureURL),
                trackCount: max(0, playlist.trackCount ?? 0),
                ownerAccountID: ownerID,
                kind: playlist.specialType == 5 ? .favorites : .playlist,
                isEditable: ownerID == String(accountID) && playlist.specialType != 5
            )
        }
    }

    func newReleaseTracks() async throws -> [MusicTrackSnapshot] {
        // Deliberately omit the account cookie jar: this is a public feed.
        let url = URL(string: Self.webOrigin + "/api/v1/discovery/new/songs?areaId=0")!
        var request = URLRequest(url: url)
        request.setValue(Self.webOrigin, forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else {
            throw MusicServiceError.invalidResponse
        }
        let feed: NeteaseNewReleaseResponse = try await decodeBusinessResponse(
            data, authenticatedRequest: false
        )
        return feed.data.filter { $0.id > 0 }.prefix(30).map {
            catalogTrack(from: $0, artistArtworkByID: [:])
        }
    }

    func homeRecommendations(
        for account: MusicSourceAccount
    ) async throws -> MusicHomeRecommendations {
        try Task.checkCancellation()
        guard account.source == .netease,
              positiveInt64(account.userID) != nil else {
            throw MusicServiceError.loginRequired
        }
        try await requireAuthenticatedSession()

        let requestRevision = sessionRevision
        let playlistData = try await weapi(
            path: "/v1/discovery/recommend/resource",
            payload: [:]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let playlistResponse: NeteaseHomePlaylistResponse = try await decodeBusinessResponse(
            playlistData,
            authenticatedRequest: true
        )

        try Task.checkCancellation()
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let trackData = try await weapi(
            path: "/v3/discovery/recommend/songs",
            payload: [:]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let trackResponse: NeteaseDailySongsResponse = try await decodeBusinessResponse(
            trackData,
            authenticatedRequest: true
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        guard let recommendedPlaylists = playlistResponse.recommend,
              let dailySongs = trackResponse.data?.dailySongs else {
            throw MusicServiceError.invalidResponse
        }

        let playlists: [MusicPlaylistSnapshot] = recommendedPlaylists.compactMap { playlist in
            let title = cleanText(playlist.name)
            guard let id = playlist.id, id > 0, !title.isEmpty else { return nil }
            return MusicPlaylistSnapshot(
                source: .netease,
                externalID: String(id),
                title: title,
                subtitle: cleanText(playlist.copywriter),
                artworkURL: secureURLString(playlist.pictureURL),
                trackCount: max(0, playlist.trackCount ?? 0),
                ownerAccountID: account.userID,
                kind: .playlist,
                isEditable: false
            )
        }
        let tracks = dailySongs.map {
            catalogTrack(from: $0, artistArtworkByID: [:])
        }
        return MusicHomeRecommendations(playlists: playlists, tracks: tracks)
    }

    func radioSections(
        for account: MusicSourceAccount?
    ) async throws -> [MusicRadioSectionSnapshot] {
        try Task.checkCancellation()
        guard account?.source == .netease || account == nil else {
            throw MusicServiceError.sourceUnavailable
        }
        try await loadStoredSessionForPublicRequest()

        let wasAuthenticated = hasAuthenticatedSession
        do {
            return try await requestRadioSections(authenticatedRequest: wasAuthenticated)
        } catch MusicServiceError.loginExpired where wasAuthenticated {
            return try await requestRadioSections(authenticatedRequest: false)
        }
    }

    func radioTracks(
        for station: MusicRadioStationSnapshot,
        account: MusicSourceAccount?
    ) async throws -> [MusicTrackSnapshot] {
        try Task.checkCancellation()
        guard station.source == .netease,
              account?.source == .netease || account == nil,
              let radioID = positiveInt64(station.externalID) else {
            throw MusicServiceError.sourceUnavailable
        }
        try await loadStoredSessionForPublicRequest()

        let wasAuthenticated = hasAuthenticatedSession
        do {
            return try await requestRadioTracks(
                radioID: radioID,
                station: station,
                authenticatedRequest: wasAuthenticated
            )
        } catch MusicServiceError.loginExpired where wasAuthenticated {
            return try await requestRadioTracks(
                radioID: radioID,
                station: station,
                authenticatedRequest: false
            )
        }
    }

    private func requestRadioSections(
        authenticatedRequest: Bool
    ) async throws -> [MusicRadioSectionSnapshot] {
        let requestRevision = sessionRevision
        let data = try await weapi(path: "/djradio/recommend/v1", payload: [:])
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseRadioRecommendationResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: authenticatedRequest,
            anonymousUnauthorizedError: .sourceUnavailable
        )
        guard let rawRadios = response.djRadios else {
            throw MusicServiceError.invalidResponse
        }
        let radios = rawRadios.compactMap(radioStation(from:))
        if !rawRadios.isEmpty, radios.isEmpty {
            throw MusicServiceError.invalidResponse
        }
        guard !radios.isEmpty else { return [] }
        return [
            MusicRadioSectionSnapshot(
                source: .netease,
                externalID: "recommended",
                title: "推荐播客",
                radios: radios
            ),
        ]
    }

    private func requestRadioTracks(
        radioID: Int64,
        station: MusicRadioStationSnapshot,
        authenticatedRequest: Bool
    ) async throws -> [MusicTrackSnapshot] {
        let requestRevision = sessionRevision
        let data = try await get(
            path: "/api/dj/program/byradio",
            queryItems: [
                URLQueryItem(name: "radioId", value: String(radioID)),
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "offset", value: "0"),
                URLQueryItem(name: "asc", value: "false"),
            ]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseRadioProgramsResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: authenticatedRequest,
            anonymousUnauthorizedError: .sourceUnavailable
        )
        guard let programs = response.programs else {
            throw MusicServiceError.invalidResponse
        }
        return programs.compactMap { radioTrack(from: $0, station: station) }
    }

    private func radioStation(
        from radio: NeteaseDJRadio
    ) -> MusicRadioStationSnapshot? {
        let title = cleanText(radio.name)
        guard let id = radio.id, id > 0, !title.isEmpty else { return nil }
        let subtitle = [
            radio.recommendationText,
            radio.copywriter,
            radio.description,
            radio.category,
            radio.dj?.nickname,
        ]
            .map(cleanText)
            .first(where: { !$0.isEmpty }) ?? ""
        return MusicRadioStationSnapshot(
            source: .netease,
            externalID: String(id),
            title: title,
            subtitle: subtitle,
            artworkURL: secureURLString(radio.pictureURL),
            episodeCount: max(0, radio.programCount ?? 0)
        )
    }

    private func radioTrack(
        from program: NeteaseRadioProgram,
        station: MusicRadioStationSnapshot
    ) -> MusicTrackSnapshot? {
        guard let song = program.mainSong else { return nil }
        let playbackID = program.mainTrackID.flatMap { $0 > 0 ? $0 : nil }
            ?? song.id.flatMap { $0 > 0 ? $0 : nil }
        guard let playbackID else { return nil }
        let title = cleanText(program.name).isEmpty
            ? cleanText(song.name)
            : cleanText(program.name)
        guard !title.isEmpty else { return nil }

        let artistSnapshots = song.artists.compactMap { artist -> MusicArtistSnapshot? in
            let name = cleanText(artist.name)
            guard !name.isEmpty else { return nil }
            return MusicArtistSnapshot(
                source: .netease,
                providerID: artist.id.flatMap { $0 > 0 ? String($0) : nil }
                    ?? displayFallbackProviderID(name),
                name: name
            )
        }
        let fallbackArtist = [
            program.dj?.nickname,
            program.radio?.name,
            station.subtitle,
            station.title,
        ]
            .map(cleanText)
            .first(where: { !$0.isEmpty }) ?? station.title
        let resolvedArtistSnapshots = artistSnapshots.isEmpty
            ? [
                MusicArtistSnapshot(
                    source: .netease,
                    providerID: displayFallbackProviderID(fallbackArtist),
                    name: fallbackArtist
                ),
            ]
            : artistSnapshots
        let artists = resolvedArtistSnapshots.map(\.name)
        let albumTitle = cleanText(song.album?.name).isEmpty
            ? station.title
            : cleanText(song.album?.name)
        let artworkURL = secureURLString(program.coverURL)
            ?? secureURLString(song.album?.pictureURL)
            ?? station.artworkURL
        let albumProviderID = song.album?.id.flatMap { $0 > 0 ? String($0) : nil }
            ?? "radio:\(station.externalID)"
        let albumSnapshot = MusicAlbumSnapshot(
            source: .netease,
            providerID: albumProviderID,
            title: albumTitle,
            artists: resolvedArtistSnapshots,
            artworkURL: artworkURL
        )
        return MusicTrackSnapshot(
            source: .netease,
            catalogID: String(playbackID),
            playbackID: String(playbackID),
            title: title,
            artists: artists,
            album: albumTitle,
            pictureID: artworkURL,
            lyricID: String(playbackID),
            duration: max(
                0,
                TimeInterval(program.durationMS ?? song.durationMS ?? 0) / 1_000
            ),
            artistSnapshots: resolvedArtistSnapshots,
            albumSnapshot: albumSnapshot
        )
    }

    func playlistTracks(id: String) async throws -> [MusicTrackSnapshot] {
        try await requireAuthenticatedSession()
        return try await fetchPlaylistTracks(id: id, authenticated: true)
    }

    func publicPlaylistTracks(id: String) async throws -> [MusicTrackSnapshot] {
        try await loadStoredSessionForPublicRequest()
        return try await fetchPlaylistTracks(id: id, authenticated: false)
    }

    private func fetchPlaylistTracks(id: String, authenticated: Bool) async throws -> [MusicTrackSnapshot] {
        try Task.checkCancellation()
        guard let playlistID = positiveInt64(id) else {
            throw MusicServiceError.requestFailed("网易云歌单 ID 无效")
        }
        let requestRevision = sessionRevision
        let data = try await weapi(
            path: "/v6/playlist/detail",
            payload: ["id": playlistID, "n": 100_000, "s": 8]
        )
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteasePlaylistDetailResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: authenticated
        )
        guard let playlist = response.playlist else {
            throw MusicServiceError.invalidResponse
        }

        let embedded = playlist.tracks ?? []
        let orderedIDs = (playlist.trackIDs ?? []).compactMap(\.id)
        guard !orderedIDs.isEmpty else {
            return embedded.compactMap(catalogTrack(from:))
        }

        var tracksByID: [Int64: NeteasePlaylistTrack] = [:]
        for track in embedded {
            if let id = track.id { tracksByID[id] = track }
        }
        let missingIDs = orderedIDs.filter { tracksByID[$0] == nil }
        if !missingIDs.isEmpty {
            for batchStart in stride(from: 0, to: missingIDs.count, by: 500) {
                try Task.checkCancellation()
                let batchEnd = min(batchStart + 500, missingIDs.count)
                let fetched = try await requestSongDetails(ids: Array(missingIDs[batchStart..<batchEnd]), authenticated: authenticated)
                for track in fetched {
                    if let id = track.id { tracksByID[id] = track }
                }
            }
        }
        return orderedIDs.compactMap { id in
            tracksByID[id].flatMap(catalogTrack(from:))
        }
    }

    func playlistMutationContext(ownerAccountID: String) async throws -> MusicPlaylistMutationContext {
        try await requireAuthenticatedSession()
        let sessionID = catalogSnapshotContextID()
        if playlistMutationOwner?.sessionID != sessionID {
            let account = try await fetchAccount()
            try Task.checkCancellation()
            guard catalogSnapshotContextID() == sessionID, let account else { throw CancellationError() }
            playlistMutationOwner = (sessionID, account.id)
        }
        let context = MusicPlaylistMutationContext(source: source, ownerAccountID: ownerAccountID, sessionID: sessionID)
        try validateMutationBinding(context)
        return context
    }

    func validatePlaylistMutationContext(_ context: MusicPlaylistMutationContext) async throws {
        try validateMutationBinding(context)
    }

    private func validateMutationBinding(_ context: MusicPlaylistMutationContext) throws {
        try Task.checkCancellation()
        guard context.source == source, hasAuthenticatedSession,
              context.sessionID == catalogSnapshotContextID(),
              playlistMutationOwner?.sessionID == context.sessionID,
              playlistMutationOwner?.accountID == context.ownerAccountID else { throw CancellationError() }
    }

    func addTrack(id: String, providerType: Int?, to playlistID: String,
                  context: MusicPlaylistMutationContext) async throws {
        try await mutateTrack(id: id, playlistID: playlistID, operation: "add", binding: context)
    }

    func removeTrack(id: String, providerType: Int?, from playlistID: String,
                     context: MusicPlaylistMutationContext) async throws {
        try await mutateTrack(id: id, playlistID: playlistID, operation: "del", binding: context)
    }

    func addTrack(id: String, to playlistID: String) async throws {
        try await mutateTrack(id: id, playlistID: playlistID, operation: "add")
    }

    func removeTrack(id: String, from playlistID: String) async throws {
        try await mutateTrack(id: id, playlistID: playlistID, operation: "del")
    }

    private func requestAvailableStreamURL(
        id: String,
        expectedDuration: TimeInterval
    ) async throws -> URL {
        // Authenticated requests carry MUSIC_U and therefore retain the user's
        // paid catalogue access. Anonymous requests use the same official API;
        // callers may fall back to UnlockService only when no official URL exists.
        // Prefer the desktop client's 192 kbps tier. Some catalogue entries only
        // expose the standard tier, so a missing URL is retried at 128 kbps.
        for level in ["higher", "standard"] {
            try Task.checkCancellation()
            if let url = try await requestStreamURL(
                id: id,
                level: level,
                expectedDuration: expectedDuration
            ) {
                return url
            }
        }
        throw MusicServiceError.streamUnavailable
    }

    // MARK: - Lyrics, account playlists, and playback

    private func requestOfficialLyrics(id: Int64) async throws -> SourceLyrics {
        do {
            let response = try await requestLyrics(
                path: "/song/lyric/v1",
                id: id,
                payload: [
                    "cp": false,
                    "lv": 0,
                    "kv": 0,
                    "tv": 0,
                    "rv": 0,
                    "yv": 0,
                    "ytv": 0,
                    "yrv": 0,
                ]
            )
            if let lyrics = sourceLyrics(from: response) { return lyrics }
        } catch is CancellationError {
            throw CancellationError()
        } catch MusicServiceError.loginExpired {
            throw MusicServiceError.loginExpired
        } catch {
            // Older catalogue entries and some anonymous sessions still use
            // the legacy lyric endpoint, so continue with the fallback below.
        }

        let response = try await requestLyrics(
            path: "/song/lyric",
            id: id,
            payload: ["lv": -1, "kv": -1, "tv": -1, "rv": -1]
        )
        guard let lyrics = sourceLyrics(from: response) else {
            throw MusicServiceError.sourceUnavailable
        }
        return lyrics
    }

    private func requestLyrics(
        path: String,
        id: Int64,
        payload: [String: Any]
    ) async throws -> NeteaseLyricsResponse {
        let requestRevision = sessionRevision
        let wasAuthenticated = hasAuthenticatedSession
        var body = payload
        body["id"] = id
        let data = try await weapi(path: path, payload: body)
        guard requestRevision == sessionRevision else { throw CancellationError() }
        return try await decodeBusinessResponse(
            data,
            authenticatedRequest: wasAuthenticated,
            anonymousUnauthorizedError: .sourceUnavailable
        )
    }

    private func sourceLyrics(from response: NeteaseLyricsResponse) -> SourceLyrics? {
        let original = cleanText(response.original?.lyric)
        guard response.noLyric != true, response.uncollected != true,
              !original.isEmpty else {
            return nil
        }
        let translated = cleanText(response.translated?.lyric)
        return SourceLyrics(
            original: original,
            translated: translated.isEmpty ? nil : translated,
            provenance: .official
        )
    }

    private func requireAuthenticatedSession() async throws {
        try await loadStoredSessionIfNeeded()
        guard hasAuthenticatedSession else { throw MusicServiceError.loginRequired }
    }

    private func requestSongDetails(ids: [Int64], authenticated: Bool = true) async throws -> [NeteasePlaylistTrack] {
        guard !ids.isEmpty else { return [] }
        let requestRevision = sessionRevision
        let selectionData: Data
        do {
            selectionData = try JSONSerialization.data(
                withJSONObject: ids.map { ["id": $0, "v": 0] }
            )
        } catch {
            throw MusicServiceError.requestFailed("无法生成网易云歌曲详情请求")
        }
        guard let selection = String(data: selectionData, encoding: .utf8) else {
            throw MusicServiceError.requestFailed("无法生成网易云歌曲详情请求")
        }
        let data = try await weapi(path: "/v3/song/detail", payload: ["c": selection])
        guard requestRevision == sessionRevision else { throw CancellationError() }
        let response: NeteaseSongDetailsResponse = try await decodeBusinessResponse(
            data,
            authenticatedRequest: authenticated
        )
        return response.songs ?? []
    }

    private func catalogTrack(from track: NeteasePlaylistTrack) -> MusicTrackSnapshot? {
        guard let id = track.id, id > 0 else { return nil }
        let artistSnapshots = track.artists.compactMap { artist -> MusicArtistSnapshot? in
            let name = cleanText(artist.name)
            guard !name.isEmpty else { return nil }
            return MusicArtistSnapshot(
                source: .netease,
                providerID: artist.id.flatMap { $0 > 0 ? String($0) : nil }
                    ?? displayFallbackProviderID(name),
                name: name
            )
        }
        let albumTitle = cleanText(track.album?.name)
        let artworkURL = secureURLString(track.album?.pictureURL)
        let albumSnapshot: MusicAlbumSnapshot?
        if let albumID = track.album?.id, albumID > 0, !albumTitle.isEmpty {
            albumSnapshot = MusicAlbumSnapshot(
                source: .netease,
                providerID: String(albumID),
                title: albumTitle,
                artists: artistSnapshots,
                artworkURL: artworkURL
            )
        } else {
            albumSnapshot = nil
        }
        return MusicTrackSnapshot(
            source: .netease,
            catalogID: String(id),
            playbackID: String(id),
            title: cleanText(track.name),
            artists: artistSnapshots.map(\.name),
            album: albumTitle,
            pictureID: artworkURL,
            lyricID: String(id),
            duration: max(0, TimeInterval(track.durationMS ?? 0) / 1_000),
            artistSnapshots: artistSnapshots,
            albumSnapshot: albumSnapshot
        )
    }

    private func catalogTrack(
        from song: NeteaseSearchSong,
        artistArtworkByID: [Int64: String]
    ) -> MusicTrackSnapshot {
        let artistSnapshots = song.artists.compactMap { artist -> MusicArtistSnapshot? in
            let name = cleanText(artist.name)
            guard !name.isEmpty else { return nil }
            return MusicArtistSnapshot(
                source: .netease,
                providerID: artist.id > 0
                    ? String(artist.id)
                    : displayFallbackProviderID(name),
                name: name,
                artworkURL: artistArtworkByID[artist.id]
                    ?? secureURLString(artist.pictureURL)
                    ?? secureURLString(artist.squarePictureURL)
            )
        }
        let albumTitle = cleanText(song.album.name)
        let artworkURL = secureURLString(song.album.pictureURL)
            ?? NeteaseCrypto.artworkURL(pictureID: song.album.pictureID)
        let albumSnapshot = song.album.id > 0 && !albumTitle.isEmpty
            ? MusicAlbumSnapshot(
                source: .netease,
                providerID: String(song.album.id),
                title: albumTitle,
                artists: artistSnapshots,
                artworkURL: artworkURL
            )
            : nil
        return MusicTrackSnapshot(
            source: .netease,
            catalogID: String(song.id),
            playbackID: String(song.id),
            title: cleanText(song.name),
            artists: artistSnapshots.map(\.name),
            album: albumTitle,
            pictureID: artworkURL,
            lyricID: String(song.id),
            duration: max(0, TimeInterval(song.durationMS) / 1_000),
            artistSnapshots: artistSnapshots,
            albumSnapshot: albumSnapshot
        )
    }

    private func catalogArtist(
        from artist: NeteaseCatalogArtist
    ) -> MusicArtistSnapshot? {
        let name = cleanText(artist.name)
        guard artist.id > 0, !name.isEmpty else { return nil }
        let artworkURL = secureURLString(artist.pictureURL)
            ?? secureURLString(artist.squarePictureURL)
        if let artworkURL {
            cacheArtistArtworkURL(artworkURL, for: artist.id)
        }
        return MusicArtistSnapshot(
            source: .netease,
            providerID: String(artist.id),
            name: name,
            artworkURL: artworkURL
        )
    }

    private func catalogArtist(
        from artist: NeteaseSearchArtist
    ) -> MusicArtistSnapshot? {
        let name = cleanText(artist.name)
        guard !name.isEmpty else { return nil }
        let artworkURL = secureURLString(artist.pictureURL)
            ?? secureURLString(artist.squarePictureURL)
        if artist.id > 0, let artworkURL {
            cacheArtistArtworkURL(artworkURL, for: artist.id)
        }
        return MusicArtistSnapshot(
            source: .netease,
            providerID: artist.id > 0
                ? String(artist.id)
                : displayFallbackProviderID(name),
            name: name,
            artworkURL: artworkURL
        )
    }

    private func catalogAlbum(
        from album: NeteaseCatalogAlbum
    ) -> MusicAlbumSnapshot? {
        let title = cleanText(album.name)
        guard album.id > 0, !title.isEmpty else { return nil }
        let rawArtists = album.artists.isEmpty
            ? album.artist.map { [$0] } ?? []
            : album.artists
        let artists = rawArtists.compactMap(catalogArtist(from:))
        return MusicAlbumSnapshot(
            source: .netease,
            providerID: String(album.id),
            title: title,
            artists: artists,
            artworkURL: secureURLString(album.pictureURL)
                ?? secureURLString(album.blurPictureURL)
                ?? NeteaseCrypto.artworkURL(pictureID: album.pictureID),
            releaseDate: album.publishTime.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        )
    }

    private func mutateTrack(id: String, playlistID: String, operation: String,
                             binding: MusicPlaylistMutationContext? = nil) async throws {
        try Task.checkCancellation()
        if let binding { try validateMutationBinding(binding) }
        guard let trackID = positiveInt64(id),
              let playlistID = positiveInt64(playlistID) else {
            throw MusicServiceError.requestFailed("网易云歌曲或歌单 ID 无效")
        }
        try await requireAuthenticatedSession()
        if let binding { try validateMutationBinding(binding) }

        let attempts = operation == "add" ? 2 : 1
        for attempt in 0..<attempts {
            if let binding { try validateMutationBinding(binding) }
            let requestRevision = sessionRevision
            let trackIDs = operation == "add" && attempt == 1
                ? "[\(trackID),\(trackID)]"
                : "[\(trackID)]"
            let data = try await weapi(
                path: "/playlist/manipulate/tracks",
                payload: [
                    "op": operation,
                    "pid": playlistID,
                    "trackIds": trackIDs,
                    "imme": "true",
                ]
            )
            guard requestRevision == sessionRevision else { throw CancellationError() }
            if let binding { try validateMutationBinding(binding) }
            if operation == "add", attempt == 0, businessCode(in: data) == 512 {
                try Task.checkCancellation()
                continue
            }
            let _: NeteaseEmptyResponse = try await decodeBusinessResponse(
                data,
                authenticatedRequest: true
            )
            if let binding { try validateMutationBinding(binding) }
            return
        }
    }

    private func positiveInt64(_ value: String) -> Int64? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = Int64(trimmed), number > 0 else { return nil }
        return number
    }

    private func businessCode(in data: Data) -> Int? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let code = object["code"] as? Int { return code }
        if let code = object["code"] as? String { return Int(code) }
        return nil
    }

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

    private func requestStreamURL(
        id: String,
        level: String,
        expectedDuration: TimeInterval
    ) async throws -> URL? {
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
        guard let item = response.data.first(where: { String($0.id) == id }),
              !NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
                  durationMilliseconds: item.durationMilliseconds,
                  expectedDurationSeconds: expectedDuration,
                  hasFreeTrialInfo: item.freeTrialInfo != nil
              ),
              let value = item.url,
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

        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost:
                throw MusicServiceError.transientNetwork("无法连接网易云音乐，请检查网络后重试")
            case .timedOut:
                throw MusicServiceError.transientNetwork("网易云音乐响应超时，请稍后重试")
            default:
                throw MusicServiceError.transientNetwork("网易云音乐请求失败：\(error.localizedDescription)")
            }
        } catch {
            throw MusicServiceError.transientNetwork("网易云音乐请求失败：\(error.localizedDescription)")
        }

        try Task.checkCancellation()
        guard let http = result.1 as? HTTPURLResponse else {
            throw MusicServiceError.invalidResponse
        }
        if requestRevision == sessionRevision {
            try await absorbSetCookies(from: http, responseURL: url)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MusicServiceError.requestFailed("网易云音乐请求失败（HTTP \(http.statusCode)）")
        }
        return result.0
    }

    private func get(path: String, queryItems: [URLQueryItem]) async throws -> Data {
        try Task.checkCancellation()
        let requestRevision = sessionRevision
        guard path.hasPrefix("/api/"),
              var components = URLComponents(string: Self.webOrigin + path) else {
            throw MusicServiceError.invalidResponse
        }
        components.queryItems = queryItems
        guard let url = components.url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "music.163.com" else {
            throw MusicServiceError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.webOrigin, forHTTPHeaderField: "Referer")
        request.setValue(cookieHeader(), forHTTPHeaderField: "Cookie")

        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost:
                throw MusicServiceError.transientNetwork("无法连接网易云音乐，请检查网络后重试")
            case .timedOut:
                throw MusicServiceError.transientNetwork("网易云音乐响应超时，请稍后重试")
            default:
                throw MusicServiceError.transientNetwork("网易云音乐请求失败：\(error.localizedDescription)")
            }
        } catch {
            throw MusicServiceError.transientNetwork("网易云音乐请求失败：\(error.localizedDescription)")
        }

        try Task.checkCancellation()
        guard let http = result.1 as? HTTPURLResponse else {
            throw MusicServiceError.invalidResponse
        }
        if requestRevision == sessionRevision {
            try await absorbSetCookies(from: http, responseURL: url)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MusicServiceError.requestFailed("网易云音乐请求失败（HTTP \(http.statusCode)）")
        }
        return result.0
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
        guard !cookies.isEmpty || needsCookiePersistence else { return }

        let hadAuthenticatedSession = hasAuthenticatedSession
        var changed = false
        let now = Date()
        for cookie in cookies {
            if cookie.value.isEmpty || cookie.expiresDate.map({ $0 <= now }) == true {
                if cookieJar.removeValue(forKey: cookie.name) != nil { changed = true }
            } else if cookieJar[cookie.name] != cookie.value {
                cookieJar[cookie.name] = cookie.value
                changed = true
            }
        }
        if changed, hadAuthenticatedSession || hasAuthenticatedSession { needsCookiePersistence = true }
        if needsCookiePersistence { try await persistCookieJar() }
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
            if value.isEmpty || value == "\"\"" {
                if cookieJar.removeValue(forKey: name) != nil { changed = true }
            } else if cookieJar[name] != value {
                cookieJar[name] = value
                changed = true
            }
        }
        if changed { needsCookiePersistence = true }
        if needsCookiePersistence { try await persistCookieJar() }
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
                needsCookiePersistence = false
                didLoadStoredSession = true
                sessionLoadTask = nil
                if !hasAuthenticatedSession, !storedSession.isEmpty {
                    // Remove anonymous jars saved by older builds. They may stay
                    // in memory for this launch, but they are not account state.
                    _ = try await KeychainSessionStore.shared.delete(
                        for: .netease, mutationRevision: UInt64(revision)
                    )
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
        let snapshot = cookieJar
        let revision = sessionRevision
        do {
            // Anonymous API cookies are useful for the current process but do
            // not represent an account and must never become stored login data.
            let accepted: Bool
            if snapshot["MUSIC_U"]?.isEmpty != false {
                accepted = try await KeychainSessionStore.shared.delete(
                    for: .netease, mutationRevision: UInt64(revision)
                )
            } else {
                accepted = try await KeychainSessionStore.shared.save(
                    snapshot, for: .netease, mutationRevision: UInt64(revision)
                )
            }
            guard accepted else { throw CancellationError() }
            if sessionRevision == revision, cookieJar == snapshot { needsCookiePersistence = false }
        } catch {
            if error is CancellationError { throw CancellationError() }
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
        _ = try? await KeychainSessionStore.shared.delete(
            for: .netease, mutationRevision: UInt64(sessionRevision)
        )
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
        guard let rawValue = value else { return nil }
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("http://") {
            return "https://" + value.dropFirst("http://".count)
        }
        return value
    }

    private func cleanText(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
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

nonisolated private struct NeteaseSearchSuggestionResponse: Decodable {
    let result: NeteaseSearchSuggestionResult?
}

nonisolated private struct NeteaseSearchKeywordSuggestionResponse: Decodable {
    let result: NeteaseSearchKeywordSuggestionResult?
}

nonisolated private struct NeteaseSearchKeywordSuggestionResult: Decodable {
    let allMatches: [NeteaseSearchKeywordMatch]?

    private enum CodingKeys: String, CodingKey {
        case allMatches = "allMatch"
    }
}

nonisolated private struct NeteaseSearchKeywordMatch: Decodable {
    let keyword: String
}

nonisolated private struct NeteaseSearchSuggestionResult: Decodable {
    let order: [String]?
    let songs: [NeteaseSuggestionSong]?
    let artists: [NeteaseCatalogArtist]?
    let albums: [NeteaseCatalogAlbum]?
    let playlists: [NeteaseSuggestionPlaylist]?
}

nonisolated private struct NeteaseSuggestionSong: Decodable {
    let id: Int64
    let name: String
    let artists: [NeteaseSearchArtist]
    let album: NeteaseSearchAlbum?
    let musicVideoID: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, name, artists, album
        case musicVideoID = "mvid"
        case compactArtists = "ar"
        case compactAlbum = "al"
        case compactMusicVideoID = "mv"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id) ?? 0
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? ""
        artists = (try? values.decodeIfPresent(
            [NeteaseSearchArtist].self,
            forKey: .artists
        )) ?? (try? values.decodeIfPresent(
            [NeteaseSearchArtist].self,
            forKey: .compactArtists
        )) ?? []
        album = (try? values.decodeIfPresent(
            NeteaseSearchAlbum.self,
            forKey: .album
        )) ?? (try? values.decodeIfPresent(
            NeteaseSearchAlbum.self,
            forKey: .compactAlbum
        ))
        musicVideoID = values.lossyInt64(forKey: .musicVideoID)
            ?? values.lossyInt64(forKey: .compactMusicVideoID)
    }
}

nonisolated private struct NeteaseSuggestionPlaylist: Decodable {
    let id: Int64
    let name: String
    let artworkURL: String?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case artworkURL = "coverImgUrl"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id) ?? 0
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? ""
        artworkURL = try? values.decodeIfPresent(String.self, forKey: .artworkURL)
    }
}

nonisolated private struct NeteaseSearchResponse: Decodable {
    let result: NeteaseSearchResult?
}

nonisolated private struct NeteaseSearchResult: Decodable {
    let songs: [NeteaseSearchSong]?
}

nonisolated private struct NeteaseHomePlaylistResponse: Decodable {
    let recommend: [NeteaseHomePlaylist]?
}

nonisolated private struct NeteaseRadioRecommendationResponse: Decodable {
    let djRadios: [NeteaseDJRadio]?
}

nonisolated private struct NeteaseDJRadio: Decodable {
    let id: Int64?
    let name: String?
    let pictureURL: String?
    let description: String?
    let recommendationText: String?
    let copywriter: String?
    let programCount: Int?
    let category: String?
    let dj: NeteaseRadioDJ?

    private enum CodingKeys: String, CodingKey {
        case id, name, desc, copywriter, programCount, category, dj
        case pictureURL = "picUrl"
        case recommendationText = "rcmdText"
        case compactRecommendationText = "rcmdtext"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id)
        name = try? values.decodeIfPresent(String.self, forKey: .name)
        pictureURL = try? values.decodeIfPresent(String.self, forKey: .pictureURL)
        description = try? values.decodeIfPresent(String.self, forKey: .desc)
        recommendationText = (try? values.decodeIfPresent(
            String.self,
            forKey: .recommendationText
        )) ?? (try? values.decodeIfPresent(
            String.self,
            forKey: .compactRecommendationText
        ))
        copywriter = try? values.decodeIfPresent(String.self, forKey: .copywriter)
        programCount = values.lossyInt(forKey: .programCount)
        category = try? values.decodeIfPresent(String.self, forKey: .category)
        dj = try? values.decodeIfPresent(NeteaseRadioDJ.self, forKey: .dj)
    }
}

nonisolated private struct NeteaseRadioDJ: Decodable {
    let nickname: String?
}

nonisolated private struct NeteaseRadioProgramsResponse: Decodable {
    let programs: [NeteaseRadioProgram]?
}

nonisolated private struct NeteaseRadioProgram: Decodable {
    let id: Int64?
    let mainTrackID: Int64?
    let name: String?
    let coverURL: String?
    let durationMS: Int64?
    let dj: NeteaseRadioDJ?
    let radio: NeteaseRadioReference?
    let mainSong: NeteaseRadioSong?

    private enum CodingKeys: String, CodingKey {
        case id, name, mainSong, dj, radio
        case mainTrackID = "mainTrackId"
        case coverURL = "coverUrl"
        case durationMS = "duration"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id)
        mainTrackID = values.lossyInt64(forKey: .mainTrackID)
        name = try? values.decodeIfPresent(String.self, forKey: .name)
        coverURL = try? values.decodeIfPresent(String.self, forKey: .coverURL)
        durationMS = values.lossyInt64(forKey: .durationMS)
        dj = try? values.decodeIfPresent(NeteaseRadioDJ.self, forKey: .dj)
        radio = try? values.decodeIfPresent(NeteaseRadioReference.self, forKey: .radio)
        mainSong = try? values.decodeIfPresent(NeteaseRadioSong.self, forKey: .mainSong)
    }
}

nonisolated private struct NeteaseRadioReference: Decodable {
    let name: String?
}

nonisolated private struct NeteaseRadioSong: Decodable {
    let id: Int64?
    let name: String?
    let artists: [NeteasePlaylistArtist]
    let album: NeteasePlaylistAlbum?
    let durationMS: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, name, artists, album, duration
        case compactArtists = "ar"
        case compactAlbum = "al"
        case compactDuration = "dt"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id)
        name = try? values.decodeIfPresent(String.self, forKey: .name)
        artists = (try? values.decodeIfPresent(
            [NeteasePlaylistArtist].self,
            forKey: .artists
        )) ?? (try? values.decodeIfPresent(
            [NeteasePlaylistArtist].self,
            forKey: .compactArtists
        )) ?? []
        album = (try? values.decodeIfPresent(
            NeteasePlaylistAlbum.self,
            forKey: .album
        )) ?? (try? values.decodeIfPresent(
            NeteasePlaylistAlbum.self,
            forKey: .compactAlbum
        ))
        durationMS = values.lossyInt64(forKey: .duration)
            ?? values.lossyInt64(forKey: .compactDuration)
    }
}

nonisolated private struct NeteaseHomePlaylist: Decodable {
    let id: Int64?
    let name: String?
    let pictureURL: String?
    let trackCount: Int?
    let copywriter: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, trackCount, copywriter
        case pictureURL = "picUrl"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id)
        name = try? values.decodeIfPresent(String.self, forKey: .name)
        pictureURL = try? values.decodeIfPresent(String.self, forKey: .pictureURL)
        trackCount = values.lossyInt(forKey: .trackCount)
        copywriter = try? values.decodeIfPresent(String.self, forKey: .copywriter)
    }
}

nonisolated private struct NeteaseDailySongsResponse: Decodable {
    let data: NeteaseDailySongsData?
}

nonisolated private struct NeteaseDailySongsData: Decodable {
    let dailySongs: [NeteaseSearchSong]?
}

nonisolated private struct NeteaseArtistSearchResponse: Decodable {
    let result: NeteaseArtistSearchResult?
}

nonisolated private struct NeteaseArtistSearchResult: Decodable {
    let artists: [NeteaseCatalogArtist]?
}

nonisolated private struct NeteaseAlbumSearchResponse: Decodable {
    let result: NeteaseAlbumSearchResult?
}

nonisolated private struct NeteaseAlbumSearchResult: Decodable {
    let albums: [NeteaseCatalogAlbum]?
}

nonisolated private struct NeteaseArtistArtworkLookup: Sendable {
    let id: Int64
    let name: String
}

nonisolated private struct NeteaseArtistArtworkMatch: Sendable {
    let id: Int64
    let artworkURL: String
}

nonisolated private struct NeteaseCatalogArtist: Decodable {
    let id: Int64
    let name: String
    let pictureURL: String?
    let squarePictureURL: String?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case pictureURL = "picUrl"
        case squarePictureURL = "img1v1Url"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id) ?? 0
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? ""
        pictureURL = try? values.decodeIfPresent(String.self, forKey: .pictureURL)
        squarePictureURL = try? values.decodeIfPresent(String.self, forKey: .squarePictureURL)
    }
}

nonisolated private struct NeteaseCatalogAlbum: Decodable {
    let publishTime: Int64?
    let id: Int64
    let name: String
    let pictureID: Int64?
    let pictureURL: String?
    let blurPictureURL: String?
    let artists: [NeteaseSearchArtist]
    let artist: NeteaseSearchArtist?

    private enum CodingKeys: String, CodingKey {
        case id, name, artists, artist, publishTime
        case pictureID = "picId"
        case pictureURL = "picUrl"
        case blurPictureURL = "blurPicUrl"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        publishTime = values.lossyInt64(forKey: .publishTime)
        id = values.lossyInt64(forKey: .id) ?? 0
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? ""
        pictureID = values.lossyInt64(forKey: .pictureID)
        pictureURL = try? values.decodeIfPresent(String.self, forKey: .pictureURL)
        blurPictureURL = try? values.decodeIfPresent(String.self, forKey: .blurPictureURL)
        artists = (try? values.decode([NeteaseSearchArtist].self, forKey: .artists)) ?? []
        artist = try? values.decodeIfPresent(NeteaseSearchArtist.self, forKey: .artist)
    }
}

nonisolated private struct NeteaseNewReleaseResponse: Decodable {
    let data: [NeteaseSearchSong]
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
        case fullArtists = "artists"
        case fullAlbum = "album"
        case fullDurationMS = "duration"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int64.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        artists = try values.decodeIfPresent([NeteaseSearchArtist].self, forKey: .artists)
            ?? values.decode([NeteaseSearchArtist].self, forKey: .fullArtists)
        album = try values.decodeIfPresent(NeteaseSearchAlbum.self, forKey: .album)
            ?? values.decode(NeteaseSearchAlbum.self, forKey: .fullAlbum)
        durationMS = try values.decodeIfPresent(Int64.self, forKey: .durationMS)
            ?? values.decode(Int64.self, forKey: .fullDurationMS)
    }
}

nonisolated private struct NeteaseSearchArtist: Decodable {
    let id: Int64
    let name: String
    let pictureURL: String?
    let squarePictureURL: String?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case pictureURL = "picUrl"
        case squarePictureURL = "img1v1Url"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id) ?? 0
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? ""
        pictureURL = try? values.decodeIfPresent(String.self, forKey: .pictureURL)
        squarePictureURL = try? values.decodeIfPresent(String.self, forKey: .squarePictureURL)
    }
}

nonisolated private struct NeteaseSearchAlbum: Decodable {
    let id: Int64
    let name: String
    let pictureID: Int64?
    let pictureURL: String?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case pictureID = "picId"
        case pictureURL = "picUrl"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id) ?? 0
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? ""
        pictureID = values.lossyInt64(forKey: .pictureID)
        pictureURL = try? values.decodeIfPresent(String.self, forKey: .pictureURL)
    }
}

nonisolated private struct NeteaseLyricsResponse: Decodable {
    let original: NeteaseLyricValue?
    let translated: NeteaseLyricValue?
    let noLyric: Bool?
    let uncollected: Bool?

    private enum CodingKeys: String, CodingKey {
        case original = "lrc"
        case translated = "tlyric"
        case noLyric = "nolyric"
        case uncollected
    }
}

nonisolated private struct NeteaseLyricValue: Decodable {
    let lyric: String?
}

nonisolated private struct NeteaseAccountPlaylistsResponse: Decodable {
    let playlist: [NeteaseAccountPlaylist]
}

nonisolated private struct NeteaseAccountPlaylist: Decodable {
    let id: Int64?
    let name: String?
    let pictureURL: String?
    let trackCount: Int?
    let creator: NeteasePlaylistCreator?
    let subscribed: Bool?
    let specialType: Int?

    private enum CodingKeys: String, CodingKey {
        case id, name, trackCount, creator, subscribed, specialType
        case pictureURL = "picUrl"
        case coverImageURL = "coverImgUrl"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id)
        name = try? values.decodeIfPresent(String.self, forKey: .name)
        pictureURL = (try? values.decodeIfPresent(String.self, forKey: .pictureURL))
            ?? (try? values.decodeIfPresent(String.self, forKey: .coverImageURL))
        trackCount = values.lossyInt(forKey: .trackCount)
        creator = try? values.decodeIfPresent(NeteasePlaylistCreator.self, forKey: .creator)
        subscribed = values.lossyBool(forKey: .subscribed)
        specialType = values.lossyInt(forKey: .specialType)
    }
}

nonisolated private struct NeteasePlaylistCreator: Decodable {
    let userID: Int64?
    let nickname: String?

    private enum CodingKeys: String, CodingKey {
        case userID = "userId"
        case nickname
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        userID = values.lossyInt64(forKey: .userID)
        nickname = try? values.decodeIfPresent(String.self, forKey: .nickname)
    }
}

nonisolated private struct NeteasePlaylistDetailResponse: Decodable {
    let playlist: NeteasePlaylistDetail?
}

nonisolated private struct NeteasePlaylistDetail: Decodable {
    let tracks: [NeteasePlaylistTrack]?
    let trackIDs: [NeteasePlaylistTrackID]?

    private enum CodingKeys: String, CodingKey {
        case tracks
        case trackIDs = "trackIds"
    }
}

nonisolated private struct NeteasePlaylistTrackID: Decodable {
    let id: Int64?

    private enum CodingKeys: String, CodingKey { case id }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id)
    }
}

nonisolated private struct NeteaseSongDetailsResponse: Decodable {
    let songs: [NeteasePlaylistTrack]?
}

nonisolated private struct NeteasePlaylistTrack: Decodable {
    let id: Int64?
    let name: String?
    let artists: [NeteasePlaylistArtist]
    let album: NeteasePlaylistAlbum?
    let durationMS: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, songID, name
        case artists = "ar"
        case album = "al"
        case durationMS = "dt"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id) ?? values.lossyInt64(forKey: .songID)
        name = try? values.decodeIfPresent(String.self, forKey: .name)
        artists = (try? values.decodeIfPresent([NeteasePlaylistArtist].self, forKey: .artists)) ?? []
        album = try? values.decodeIfPresent(NeteasePlaylistAlbum.self, forKey: .album)
        durationMS = values.lossyInt64(forKey: .durationMS)
    }
}

nonisolated private struct NeteasePlaylistArtist: Decodable {
    let id: Int64?
    let name: String

    private enum CodingKeys: String, CodingKey { case id, name }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lossyInt64(forKey: .id)
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? ""
    }
}

nonisolated private struct NeteasePlaylistAlbum: Decodable {
    let id: Int64?
    let name: String?
    let pictureURL: String?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case pictureURL = "picUrl"
    }
}

nonisolated private struct NeteaseEmptyResponse: Decodable {}

nonisolated private extension KeyedDecodingContainer {
    func lossyInt64(forKey key: Key) -> Int64? {
        if let value = try? decode(Int64.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return Int64(value) }
        if let value = try? decode(String.self, forKey: key) { return Int64(value) }
        return nil
    }

    func lossyInt(forKey key: Key) -> Int? {
        if let value = try? decode(Int.self, forKey: key) { return value }
        if let value = try? decode(Int64.self, forKey: key) { return Int(exactly: value) }
        if let value = try? decode(String.self, forKey: key) { return Int(value) }
        return nil
    }

    func lossyBool(forKey key: Key) -> Bool? {
        if let value = try? decode(Bool.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return value != 0 }
        if let value = try? decode(String.self, forKey: key) {
            switch value.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        return nil
    }
}

nonisolated private struct NeteaseArtistDetailResponse: Decodable {
    let hotSongs: [NeteasePlaylistTrack]?
}
nonisolated private struct NeteaseArtistSongsResponse: Decodable {
    let songs: [NeteasePlaylistTrack]?
    let total: Int?
    let more: Bool?
}
nonisolated private struct NeteaseArtistAlbumsResponse: Decodable {
    let hotAlbums: [NeteaseCatalogAlbum]?
    let more: Bool?
}
nonisolated private struct NeteaseAlbumDetailResponse: Decodable {
    let songs: [NeteasePlaylistTrack]?
}
