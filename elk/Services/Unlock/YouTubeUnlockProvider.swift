import Foundation

/// Experimental, anonymous resolver, enabled explicitly in channel settings.
/// No catalog identifiers or account state enter it.
nonisolated struct YouTubeRecording: Sendable {
    let title: String
    let artists: [String]
    let album: String
    let duration: TimeInterval
}

nonisolated struct YouTubeCandidate: Sendable {
    let videoID: String
    let recording: YouTubeRecording
}

nonisolated struct YouTubeAudio: Sendable {
    let url: URL
    let videoID: String
    let bitrate: Int
    let size: Int64
}

nonisolated enum YouTubeUnlockStage: Int, Sendable {
    case checkingService, searching, resolvingAudio, checkingAudio, audioReachable

    var message: String {
        switch self {
        case .checkingService: "正在检查 YouTube Music 是否可用…"
        case .searching: "YouTube Music 可用，正在查找匹配的歌曲…"
        case .resolvingAudio: "正在获取 YouTube 音频地址…"
        case .checkingAudio: "正在检查 Google Video 音频地址是否可达…"
        case .audioReachable: "音频地址可达，正在验证播放…"
        }
    }
}

nonisolated enum YouTubeUnlockError: Error, LocalizedError, Equatable {
    case regionUnavailable, bootstrapChanged, invalidResponse, noMatchingRecording
    case playbackUnavailable, playerTransformRequired, unsupportedAudio, expiredURL
    case http(Int), transport, timedOut
    case unsupportedClient, audioTransport, audioHTTP(Int), invalidAudioResponse
    case loginRequired, verificationRequired

    var errorDescription: String? {
        switch self {
        case .regionUnavailable: "music.youtube.com 返回地区限制，请检查代理出口后重试"
        case .bootstrapChanged: "无法识别 YouTube Music 页面，请稍后重试"
        case .invalidResponse: "YouTube 返回了无法识别的播放信息"
        case .noMatchingRecording: "YouTube Music 未找到匹配的歌曲版本"
        case .playbackUnavailable: "YouTube 暂时无法播放这首歌曲"
        case .playerTransformRequired: "这首歌曲需要额外的音频签名解析，实验模块暂不支持"
        case .unsupportedAudio: "这首歌曲暂无实验模块支持的音频格式"
        case .expiredURL: "YouTube 音频地址已过期，请重试"
        case .http(let status): "music.youtube.com 请求失败（HTTP \(status)）"
        case .transport: "无法连接 music.youtube.com，请检查网络或代理规则后重试"
        case .timedOut: "YouTube Music 解析超时，请重试"
        case .unsupportedClient: "YouTube Music 拒绝了当前客户端版本，请更新实验模块"
        case .audioTransport: "YouTube Music 可用，但无法读取 googlevideo.com 音频，请检查代理规则后重试"
        case .audioHTTP(let status): "googlevideo.com 音频请求失败（HTTP \(status)），请重试获取音频地址"
        case .invalidAudioResponse: "googlevideo.com 未返回有效音频数据，无法确认音频地址可用"
        case .loginRequired: "YouTube 要求登录后播放，匿名实验模块暂不支持"
        case .verificationRequired: "YouTube 要求登录以验证非机器人，匿名实验模块暂不支持"
        }
    }
}

actor YouTubeUnlockProvider {
    static let shared = YouTubeUnlockProvider()
    private let session: URLSession
    private static let origin = "https://music.youtube.com"
    // A bare Mozilla/5.0 is served the deprecated-browser page, not Music.
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: config)
        }
    }

    /// A successful bootstrap only establishes service access, never audio access.
    func checkService() async throws {
        _ = try Self.bootstrap(try await request(path: "/", timeout: 3))
    }

    func resolve(_ query: YouTubeRecording,
                 onProgress: @escaping @Sendable (YouTubeUnlockStage) async -> Void = { _ in }) async throws -> YouTubeAudio {
        try await withThrowingTaskGroup(of: YouTubeAudio.self) { group in
            group.addTask { try await self.resolveRecording(query, onProgress: onProgress) }
            group.addTask {
                try await Task.sleep(for: .seconds(30))
                throw YouTubeUnlockError.timedOut
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func resolveRecording(_ query: YouTubeRecording,
                                  onProgress: @Sendable (YouTubeUnlockStage) async -> Void) async throws -> YouTubeAudio {
        try Task.checkCancellation()
        guard !query.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              query.artists.contains(where: { !Self.normalize($0).isEmpty && $0 != "未知艺人" })
        else { throw YouTubeUnlockError.noMatchingRecording }

        await onProgress(.checkingService)
        let page = try await request(path: "/")
        let bootstrap = try Self.bootstrap(page)
        await onProgress(.searching)
        let text = ([query.title] + Array(query.artists.prefix(2))).joined(separator: " ")
        let search = try await request(path: "/youtubei/v1/search", payload: [
            "context": bootstrap.context,
            "query": text,
            // Music-only search, documented by ytmusicapi's get_search_params.
            "params": "EgWKAQIIAWoMEA4QChADEAQQCRAF",
        ])
        let candidates = try Self.candidates(search).filter { Self.matches($0.recording, query) }
        guard !candidates.isEmpty else { throw YouTubeUnlockError.noMatchingRecording }

        var lastError: Error = YouTubeUnlockError.playbackUnavailable
        // Bounded candidate attempts; never play the first search hit blindly.
        for candidate in candidates.prefix(3) {
            try Task.checkCancellation()
            do {
                await onProgress(.resolvingAudio)
                let response = try await request(path: "/youtubei/v1/player", payload: [
                    "context": bootstrap.context,
                    "videoId": candidate.videoID,
                ])
                let audio = try Self.audio(response, candidate: candidate, now: Date())
                await onProgress(.checkingAudio)
                try await checkAudioReachability(audio)
                try Task.checkCancellation()
                await onProgress(.audioReachable)
                return audio
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if let failure = error as? YouTubeUnlockError {
                    switch failure {
                    case .loginRequired, .verificationRequired, .regionUnavailable,
                         .unsupportedClient, .bootstrapChanged, .transport, .timedOut, .http:
                        throw failure
                    default: break
                    }
                }
                lastError = error
            }
        }
        throw lastError
    }

    private func request(path: String, payload: [String: Any]? = nil, timeout: TimeInterval = 12) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: URL(string: Self.origin + path)!)
        request.timeoutInterval = timeout
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue(Self.origin + "/", forHTTPHeaderField: "Referer")
        if let payload {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        }
        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw YouTubeUnlockError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else { throw YouTubeUnlockError.http(http.statusCode) }
            guard !data.isEmpty else { throw YouTubeUnlockError.invalidResponse }
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as YouTubeUnlockError {
            throw error
        } catch {
            throw YouTubeUnlockError.transport
        }
    }

    /// Probe the signed resource, not the Google Video root domain. Read at most
    /// the first byte, even if the server ignores Range and streams the full song.
    func checkAudioReachability(_ audio: YouTubeAudio) async throws {
        try Task.checkCancellation()
        guard Self.isAudioURL(audio.url) else { throw YouTubeUnlockError.invalidAudioResponse }
        var request = URLRequest(url: audio.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: YouTubeAudioRedirectPolicy())
            defer { bytes.task.cancel() }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw YouTubeUnlockError.invalidAudioResponse }
            guard http.statusCode == 200 || http.statusCode == 206 else {
                throw YouTubeUnlockError.audioHTTP(http.statusCode)
            }
            guard let url = http.url, Self.isAudioURL(url),
                  http.mimeType?.lowercased() == "audio/mp4" else {
                throw YouTubeUnlockError.invalidAudioResponse
            }
            var iterator = bytes.makeAsyncIterator()
            guard try await iterator.next() != nil else { throw YouTubeUnlockError.invalidAudioResponse }
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as YouTubeUnlockError {
            throw error
        } catch {
            throw YouTubeUnlockError.audioTransport
        }
    }

    static func isAudioURL(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.scheme == "https" && parts.host?.lowercased().hasSuffix(".googlevideo.com") == true
            && parts.user == nil && parts.password == nil && parts.fragment == nil
            && (parts.port == nil || parts.port == 443)
    }

    struct Bootstrap {
        let context: [String: Any]
    }

    static func bootstrap(_ data: Data) throws -> Bootstrap {
        let page = String(decoding: data, as: UTF8.self)
        if page.localizedCaseInsensitiveContains("Your browser is deprecated. Please upgrade.") {
            throw YouTubeUnlockError.unsupportedClient
        }
        if page.localizedCaseInsensitiveContains("YouTube Music is not available in your area")
            || page.localizedCaseInsensitiveContains("YouTube Music is not available in your country") {
            throw YouTubeUnlockError.regionUnavailable
        }
        var remaining = page[...]
        while let marker = remaining.range(of: "ytcfg.set(") {
            remaining = remaining[marker.upperBound...]
            guard let object = balancedJSONObject(remaining),
                  let config = try? JSONSerialization.jsonObject(with: Data(object.utf8)) as? [String: Any]
            else { continue }
            if let version = config["INNERTUBE_CLIENT_VERSION"] as? String, !version.isEmpty {
                var client: [String: Any] = ["clientName": "WEB_REMIX", "clientVersion": version, "hl": "en"]
                if let visitor = config["VISITOR_DATA"] as? String { client["visitorData"] = visitor }
                return Bootstrap(context: ["client": client])
            }
        }
        throw YouTubeUnlockError.bootstrapChanged
    }

    private static func balancedJSONObject(_ text: Substring) -> Substring? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0, quoted = false, escaped = false
        for index in text[start...].indices {
            let c = text[index]
            if quoted {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { quoted = false }
            } else if c == "\"" { quoted = true }
            else if c == "{" { depth += 1 }
            else if c == "}" {
                depth -= 1
                if depth == 0 { return text[start...index] }
            }
        }
        return nil
    }

    static func candidates(_ data: Data) throws -> [YouTubeCandidate] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contents = object["contents"] else { throw YouTubeUnlockError.invalidResponse }
        var result: [YouTubeCandidate] = []
        var seen = Set<String>()
        for row in objects(named: "musicResponsiveListItemRenderer", in: contents) {
            let columns = row["flexColumns"] as? [[String: Any]] ?? []
            let texts = columns.compactMap { $0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] }
            let runs = texts.flatMap { ($0["text"] as? [String: Any])?["runs"] as? [[String: Any]] ?? [] }
            guard let titleRuns = (texts.first?["text"] as? [String: Any])?["runs"] as? [[String: Any]],
                  let endpoint = objects(named: "watchEndpoint", in: row).first(where: { endpoint in
                      let configs = endpoint["watchEndpointMusicSupportedConfigs"] as? [String: Any]
                      let music = configs?["watchEndpointMusicConfig"] as? [String: Any]
                      return music?["musicVideoType"] as? String == "MUSIC_VIDEO_TYPE_ATV"
                  }),
                  let id = endpoint["videoId"] as? String,
                  validVideoID(id), seen.insert(id).inserted
            else { continue }
            let title = titleRuns.compactMap { $0["text"] as? String }.joined()
            var artists: [String] = [], album = ""
            for run in runs {
                guard let text = run["text"] as? String,
                      let nav = run["navigationEndpoint"] as? [String: Any],
                      let browse = nav["browseEndpoint"] as? [String: Any],
                      let configs = browse["browseEndpointContextSupportedConfigs"] as? [String: Any],
                      let music = configs["browseEndpointContextMusicConfig"] as? [String: Any]
                else { continue }
                switch music["pageType"] as? String {
                case "MUSIC_PAGE_TYPE_ARTIST": artists.append(text)
                case "MUSIC_PAGE_TYPE_ALBUM": album = text
                default: break
                }
            }
            let duration = runs.compactMap { ($0["text"] as? String).flatMap(parseDuration) }.last ?? 0
            result.append(YouTubeCandidate(videoID: id, recording: YouTubeRecording(
                title: title, artists: artists, album: album, duration: duration)))
        }
        return result
    }

    static func matches(_ candidate: YouTubeRecording, _ expected: YouTubeRecording) -> Bool {
        guard !normalize(expected.title).isEmpty, normalize(candidate.title) == normalize(expected.title),
              expected.artists.map(normalize).filter({ !$0.isEmpty }).contains(where: candidate.artists.map(normalize).contains)
        else { return false }
        var hasEvidence = false
        if !normalize(candidate.album).isEmpty, !normalize(expected.album).isEmpty {
            guard normalize(candidate.album) == normalize(expected.album) else { return false }
            hasEvidence = true
        }
        if candidate.duration > 0, expected.duration > 0 {
            guard abs(candidate.duration - expected.duration) <= 5 else { return false }
            hasEvidence = true
        }
        return hasEvidence
    }

    static func audio(_ data: Data, candidate: YouTubeCandidate, now: Date) throws -> YouTubeAudio {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = object["playabilityStatus"] as? [String: Any],
              let state = status["status"] as? String else { throw YouTubeUnlockError.invalidResponse }
        if state == "LOGIN_REQUIRED" {
            let reason = status["reason"] as? String ?? ""
            throw reason.localizedCaseInsensitiveContains("not a bot")
                ? YouTubeUnlockError.verificationRequired : YouTubeUnlockError.loginRequired
        }
        guard state == "OK" else { throw YouTubeUnlockError.playbackUnavailable }
        guard let details = object["videoDetails"] as? [String: Any],
              details["videoId"] as? String == candidate.videoID,
              details["isLive"] as? Bool != true,
              details["isLiveContent"] as? Bool != true,
              let length = details["lengthSeconds"] as? String, let duration = Double(length), duration > 0,
              candidate.recording.duration <= 0 || abs(duration - candidate.recording.duration) <= 5,
              let streaming = object["streamingData"] as? [String: Any],
              let formats = streaming["adaptiveFormats"] as? [[String: Any]]
        else { throw YouTubeUnlockError.invalidResponse }
        var lastError = YouTubeUnlockError.unsupportedAudio
        for format in formats.sorted(by: { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }) {
            guard let mime = format["mimeType"] as? String, mime.hasPrefix("audio/mp4"), mime.contains("mp4a"),
                  format["drmFamilies"] == nil,
                  let bitrate = format["bitrate"] as? Int, bitrate > 0,
                  let length = format["contentLength"] as? String, let size = Int64(length), size > 0
            else { continue }
            if format["signatureCipher"] != nil || format["cipher"] != nil {
                lastError = .playerTransformRequired
                continue
            }
            guard let raw = format["url"] as? String, let url = URL(string: raw), Self.isAudioURL(url),
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            else { continue }
            if parts.queryItems?.contains(where: { $0.name == "n" }) == true {
                lastError = .playerTransformRequired
                continue
            }
            guard let expiry = parts.queryItems?.first(where: { $0.name == "expire" })?.value.flatMap(Double.init),
                  expiry > now.timeIntervalSince1970 + 60 else {
                lastError = .expiredURL
                continue
            }
            return YouTubeAudio(url: url, videoID: candidate.videoID, bitrate: bitrate / 1000, size: size)
        }
        throw lastError
    }

    private static func validVideoID(_ id: String) -> Bool {
        id.count == 11 && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }

    private static func parseDuration(_ value: String) -> TimeInterval? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        return numbers.reduce(0.0) { $0 * 60 + Double($1) }
    }

    private static func normalize(_ text: String) -> String {
        let simplified = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        let folded = simplified.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.unicodeScalars.filter(CharacterSet.alphanumerics.contains)).lowercased()
    }

    private static func objects(named name: String, in value: Any, depth: Int = 0) -> [[String: Any]] {
        guard depth < 30 else { return [] }
        if let object = value as? [String: Any] {
            if let found = object[name] as? [String: Any] { return [found] }
            return object.values.flatMap { objects(named: name, in: $0, depth: depth + 1) }
        }
        if let array = value as? [Any] { return array.flatMap { objects(named: name, in: $0, depth: depth + 1) } }
        return []
    }
}

/// Keep signed audio requests on the same allowlisted transport during redirects.
private nonisolated final class YouTubeAudioRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(YouTubeUnlockProvider.isAudioURL) == true ? request : nil)
    }
}
