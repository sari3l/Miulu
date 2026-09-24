import AVFoundation
import Darwin
import Foundation
import Synchronization

nonisolated enum CatalogSource: String, Sendable { case mock, netease, qq, joox, spotify }
nonisolated struct Track {
    let source: CatalogSource
    let playbackID: String
    let name: String
    let artistNames: [String]
    let albumName: String
    let duration: TimeInterval
}
nonisolated struct CatalogLyricsRequest {
    let source: CatalogSource
    let lyricID: String?
    let playbackID: String
}

@main
struct YouTubeUnlockProbe {
    static let recording = YouTubeRecording(title: "Never Gonna Give You Up", artists: ["Rick Astley"],
                                            album: "Whenever You Need Somebody", duration: 213)
    static let firstID = "AAAAAAAAAAA", secondID = "BBBBBBBBBBB"
    static let bootstrap = Data(#"<script>ytcfg.set({"INNERTUBE_CLIENT_VERSION":"fixture-version","VISITOR_DATA":"anonymous-fixture"});</script>"#.utf8)

    @MainActor
    static func main() async {
        do {
            if CommandLine.arguments.contains("--live") {
                let result = try await withThrowingTaskGroup(of: String.self) { group in
                    group.addTask { try await live() }
                    group.addTask {
                        try await Task.sleep(for: .seconds(60))
                        throw Failure("Live probe exceeded 60 seconds")
                    }
                    defer { group.cancelAll() }
                    return try await group.next()!
                }
                print(result)
            } else {
                try await fixtures()
            }
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }

    @MainActor
    static func live() async throws -> String {
        print("LIVE: anonymous YouTube Music search → matching recording → audio → muted AVPlayer → seek")
        let query = UnblockQuery(Track(source: .qq, playbackID: "unused-by-youtube",
                                      name: recording.title, artistNames: recording.artists,
                                      albumName: recording.album, duration: recording.duration))
        let audio = try await UnblockService.resolve(query, channel: .youtube, onYouTubeProgress: { stage in
            print("LIVE: \(stage.message)")
        })
        print("LIVE: resolved \(audio.bitrate) kbps; checking AVFoundation (signed URL omitted)")
        let asset = AVURLAsset(url: audio.url)
        guard try await asset.load(.isPlayable) else { throw Failure("AVFoundation rejected the audio") }
        let duration = try await asset.load(.duration).seconds
        try require(duration.isFinite && abs(duration - recording.duration) <= 5, "Playable resource has the wrong duration")
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        try await waitUntil(seconds: 15) { item.status == .readyToPlay }
        player.play()
        try await waitUntil(seconds: 12) { player.currentTime().seconds >= 2 }
        let target = min(30.0, duration / 2)
        let sought = await player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try require(sought && abs(player.currentTime().seconds - target) < 1, "AVPlayer seek failed")
        player.play()
        try await waitUntil(seconds: 12) { player.currentTime().seconds > target + 2 }
        return "PASS: LIVE matched recording, playable AAC, continuous playback and seek"
    }

    @MainActor
    static func waitUntil(seconds: Double, predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !predicate() {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure("AVPlayer did not reach the required playback state") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    static func fixtures() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let provider = YouTubeUnlockProvider(session: session)

        FixtureProtocol.install { request in
            try require(request.url?.path == "/" && request.timeoutInterval == 3,
                        "Health probe must stop after bounded bootstrap")
            return (200, bootstrap)
        }
        try await provider.checkService()
        try require(FixtureProtocol.count == 1, "Health probe must not search or claim playable audio")
        FixtureProtocol.install { _ in (200, Data("<title>YouTube Music is not available in your area</title>".utf8)) }
        try await expect(.regionUnavailable) { try await provider.checkService() }

        let candidate = YouTubeCandidate(videoID: firstID, recording: recording)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let good = try json(player(firstID))
        let audio = try YouTubeUnlockProvider.audio(good, candidate: candidate, now: now)
        try require(audio.bitrate == 128 && audio.size == 3_408_000, "Incorrect stream metadata")

        let alternatives = [
            YouTubeRecording(title: "Never Gonna Give You Up (Live)", artists: recording.artists, album: recording.album, duration: 213),
            YouTubeRecording(title: recording.title, artists: ["Cover Artist"], album: recording.album, duration: 213),
            YouTubeRecording(title: recording.title, artists: recording.artists, album: "Remastered", duration: 213),
            YouTubeRecording(title: recording.title, artists: recording.artists, album: recording.album, duration: 240),
            YouTubeRecording(title: recording.title, artists: recording.artists, album: "", duration: 0),
        ]
        for wrong in alternatives {
            try require(!YouTubeUnlockProvider.matches(wrong, recording), "Accepted a different or unverified recording")
        }

        let traditional = YouTubeRecording(title: "夜曲", artists: ["周杰倫"], album: "十一月的蕭邦", duration: 226)
        let simplified = YouTubeRecording(title: "夜曲", artists: ["周杰伦"], album: "十一月的萧邦", duration: 226)
        try require(YouTubeUnlockProvider.matches(traditional, simplified), "Lost simplified/traditional matching")

        for (url, error) in [
            ("http://r1.googlevideo.com/videoplayback?expire=4102444800", YouTubeUnlockError.unsupportedAudio),
            ("https://r1.googlevideo.com.evil.example/videoplayback?expire=4102444800", .unsupportedAudio),
            ("https://user@r1.googlevideo.com/videoplayback?expire=4102444800", .unsupportedAudio),
            ("https://r1.googlevideo.com/videoplayback?expire=1699999999", .expiredURL),
            ("https://r1.googlevideo.com/videoplayback?expire=4102444800&n=unresolved", .playerTransformRequired),
        ] {
            var payload = player(firstID)
            var format = audioFormat; format["url"] = url
            payload["streamingData"] = ["adaptiveFormats": [format]]
            try await expect(error) { _ = try YouTubeUnlockProvider.audio(json(payload), candidate: candidate, now: now) }
        }
        var ciphered = player(firstID)
        var cipherFormat = audioFormat
        cipherFormat.removeValue(forKey: "url")
        cipherFormat["signatureCipher"] = "s=unresolved&url=https%3A%2F%2Fr1.googlevideo.com"
        ciphered["streamingData"] = ["adaptiveFormats": [cipherFormat]]
        try await expect(.playerTransformRequired) { _ = try YouTubeUnlockProvider.audio(json(ciphered), candidate: candidate, now: now) }
        try await expect(.invalidResponse) { _ = try YouTubeUnlockProvider.audio(json(player(secondID)), candidate: candidate, now: now) }
        try await expect(.loginRequired) {
            _ = try YouTubeUnlockProvider.audio(json(["playabilityStatus": ["status": "LOGIN_REQUIRED"]]), candidate: candidate, now: now)
        }
        try await expect(.verificationRequired) {
            _ = try YouTubeUnlockProvider.audio(json(["playabilityStatus": ["status": "LOGIN_REQUIRED",
                                                    "reason": "Sign in to confirm you’re not a bot"]]), candidate: candidate, now: now)
        }
        try await expect(.playbackUnavailable) {
            _ = try YouTubeUnlockProvider.audio(json(["playabilityStatus": ["status": "UNPLAYABLE"]]), candidate: candidate, now: now)
        }

        FixtureProtocol.install { request in
            try validate(request)
            switch request.url!.path {
            case "/": return (200, bootstrap)
            case "/youtubei/v1/search":
                let body = try body(request)
                try require(body["query"] as? String == "Never Gonna Give You Up Rick Astley", "Unexpected search metadata")
                let live = row("LLLLLLLLLLL", title: recording.title + " (Live)")
                let video = row("MMMMMMMMMMM", type: "MUSIC_VIDEO_TYPE_OMV")
                return (200, try search([live, video, row(firstID), row(firstID), row(secondID)]))
            case "/youtubei/v1/player":
                let id = try body(request)["videoId"] as? String
                if id == firstID { return (200, try json(["playabilityStatus": ["status": "UNPLAYABLE"]])) }
                try require(id == secondID, "Resolved a duplicate, live or video candidate")
                return (200, try json(player(secondID)))
            case "/videoplayback": return (206, Data([0]))
            default: throw Failure("Unexpected endpoint")
            }
        }
        let stages = Mutex<[YouTubeUnlockStage]>([])
        let resolved = try await provider.resolve(recording, onProgress: { stage in stages.withLock { $0.append(stage) } })
        try require(resolved.videoID == secondID && FixtureProtocol.count == 5, "Candidate retry/deduplication failed")
        try require(stages.withLock { $0 } == [.checkingService, .searching, .resolvingAudio, .resolvingAudio, .checkingAudio, .audioReachable],
                    "Reported audio availability before checking the resource")

        let query = UnblockQuery(Track(source: .qq, playbackID: "private-qq-id",
                                      name: recording.title, artistNames: recording.artists,
                                      albumName: recording.album, duration: recording.duration))
        let pyncmd = PyncmdClient(session: session)
        let integrated = try await UnblockService.resolve(query, channel: .youtube, client: pyncmd, youtubeClient: provider)
        try require(integrated.channel == .youtube && integrated.bitrate == 128 && FixtureProtocol.count == 10,
                    "Unlock did not retain YouTube channel provenance")

        FixtureProtocol.install { _ in (200, Data("<title>YouTube Music is not available in your area</title>".utf8)) }
        try await expect(.regionUnavailable) { _ = try await provider.resolve(recording) }
        try require(FixtureProtocol.count == 1, "Region failure continued into search")
        try await expect(.regionUnavailable) {
            _ = try await UnblockService.resolve(query, channel: .youtube, client: pyncmd, youtubeClient: provider)
        }
        try require(FixtureProtocol.count == 2, "YouTube failure silently switched to pyncmd")

        FixtureProtocol.install { request in
            request.url!.path == "/" ? (200, bootstrap) : (200, try search([row(firstID, title: "Wrong Song")]))
        }
        try await expect(.noMatchingRecording) { _ = try await provider.resolve(recording) }
        try require(FixtureProtocol.count == 2, "No-match issued a player request")

        FixtureProtocol.install { _ in (429, Data("rate limited".utf8)) }
        try await expect(.http(429)) { _ = try await provider.resolve(recording) }
        FixtureProtocol.install { _ in (200, Data("<html>consent page</html>".utf8)) }
        try await expect(.bootstrapChanged) { _ = try await provider.resolve(recording) }
        FixtureProtocol.install { _ in (200, Data("<title>Your browser is deprecated. Please upgrade.</title>".utf8)) }
        try await expect(.unsupportedClient) { _ = try await provider.resolve(recording) }
        FixtureProtocol.install { _ in throw URLError(.cannotFindHost) }
        try await expect(.transport) { _ = try await provider.resolve(recording) }
        try require(FixtureProtocol.count == 1, "Unreachable Music service continued to search")

        stages.withLock { $0 = [] }
        FixtureProtocol.install { request in
            try validate(request)
            switch request.url!.path {
            case "/": return (200, bootstrap)
            case "/youtubei/v1/search": return (200, try search([row(firstID)]))
            case "/youtubei/v1/player": return (200, try json(player(firstID)))
            case "/videoplayback": throw URLError(.cannotConnectToHost)
            default: throw Failure("Unexpected endpoint")
            }
        }
        try await expect(.audioTransport) {
            _ = try await provider.resolve(recording, onProgress: { stage in stages.withLock { $0.append(stage) } })
        }
        try require(FixtureProtocol.count == 4 && stages.withLock { $0.last } == .checkingAudio,
                    "Music availability incorrectly implied that Google Video was reachable")

        FixtureProtocol.install { _ in (403, Data("forbidden".utf8)) }
        try await expect(.audioHTTP(403)) { try await provider.checkAudioReachability(audio) }
        FixtureProtocol.install { _ in throw URLError(.timedOut) }
        try await expect(.audioTransport) { try await provider.checkAudioReachability(audio) }
        FixtureProtocol.install { _ in (206, Data()) }
        try await expect(.invalidAudioResponse) { try await provider.checkAudioReachability(audio) }
        FixtureProtocol.install(headers: ["Content-Type": "text/html"]) { _ in (200, Data("blocked".utf8)) }
        try await expect(.invalidAudioResponse) { try await provider.checkAudioReachability(audio) }
        for status in [200, 206] {
            FixtureProtocol.install { request in
                try validate(request)
                return (status, Data([0]))
            }
            try await provider.checkAudioReachability(audio)
        }
        FixtureProtocol.install { _ in throw URLError(.cancelled) }
        do {
            try await provider.checkAudioReachability(audio)
            throw Failure("Audio probe swallowed cancellation")
        } catch is CancellationError { }
        try require(FixtureProtocol.count == 1, "Cancelled audio probe continued")
        FixtureProtocol.install { _ in throw URLError(.cancelled) }
        do {
            _ = try await provider.resolve(recording)
            throw Failure("Cancellation was swallowed")
        } catch is CancellationError { }
        try require(FixtureProtocol.count == 1, "Cancelled request continued")

        FixtureProtocol.install { _ in throw URLError(.cancelled) }
        do {
            _ = try await UnblockService.resolve(query, channel: .youtube, client: pyncmd, youtubeClient: provider)
            throw Failure("Unlock integration swallowed cancellation")
        } catch is CancellationError { }
        try require(FixtureProtocol.count == 1, "Unlock continued after cancellation")

        print("PASS: contract fixtures — matching, deduplication, retry, anonymous requests, region/HTTP errors, cancellation, stream host/expiry/identity, unsupported transforms")
        print("PASS: UnblockService YouTube routing/provenance, failure isolation and cancellation")
        print("PASS: Music service and Google Video checked separately; audio HTTP/transport/empty/HTML failures, bounded reads, progress and cancellation")
        print("NOTE: fixtures do not establish real playback; YouTube remains opt-in until live playback passes")
    }

    static func validate(_ request: URLRequest) throws {
        try require(request.url?.scheme == "https", "Unexpected transport scheme")
        if request.url?.host == "music.youtube.com" {
            try require(request.value(forHTTPHeaderField: "User-Agent")?.contains("Safari/") == true,
                        "Music request used a deprecated browser identity")
        } else {
            try require(request.url?.host == "r1.googlevideo.com" && request.httpMethod == "GET"
                        && request.value(forHTTPHeaderField: "Range") == "bytes=0-0", "Unexpected audio reachability request")
        }
        try require(request.value(forHTTPHeaderField: "Cookie") == nil && request.value(forHTTPHeaderField: "Authorization") == nil,
                    "Account credentials reached the anonymous resolver")
    }

    static func body(_ request: URLRequest) throws -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(contentsOf: buffer.prefix(n))
            }
        }
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    static var audioFormat: [String: Any] {
        ["mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 128_000, "contentLength": "3408000",
         "url": "https://r1.googlevideo.com/videoplayback?expire=4102444800"]
    }

    static func player(_ id: String) -> [String: Any] {
        ["playabilityStatus": ["status": "OK"],
         "videoDetails": ["videoId": id, "lengthSeconds": "213", "isLive": false],
         "streamingData": ["adaptiveFormats": [audioFormat]]]
    }

    static func row(_ id: String, title: String = recording.title, type: String = "MUSIC_VIDEO_TYPE_ATV") -> [String: Any] {
        func run(_ text: String, _ type: String) -> [String: Any] {
            ["text": text, "navigationEndpoint": ["browseEndpoint": [
                "browseEndpointContextSupportedConfigs": ["browseEndpointContextMusicConfig": ["pageType": type]]]]]
        }
        let watch: [String: Any] = ["videoId": id, "watchEndpointMusicSupportedConfigs": ["watchEndpointMusicConfig": ["musicVideoType": type]]]
        let columns: [[[String: Any]]] = [
            [["text": title, "navigationEndpoint": ["watchEndpoint": watch]]],
            [run("Rick Astley", "MUSIC_PAGE_TYPE_ARTIST"), ["text": " • "],
             run(recording.album, "MUSIC_PAGE_TYPE_ALBUM"), ["text": " • "], ["text": "3:33"]],
        ]
        return ["musicResponsiveListItemRenderer": [
            "playlistItemData": ["videoId": id],
            "flexColumns": columns.map { ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": $0]]] },
        ]]
    }

    static func search(_ rows: [[String: Any]]) throws -> Data {
        try json(["contents": ["tabbedSearchResultsRenderer": ["tabs": [
            ["tabRenderer": ["content": ["sectionListRenderer": ["contents": [
                ["musicShelfRenderer": ["contents": rows]],
            ]]]]],
        ]]]])
    }

    static func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    static func require(_ value: Bool, _ message: String) throws { if !value { throw Failure(message) } }
    static func expect(_ expected: YouTubeUnlockError, operation: () async throws -> Void) async throws {
        do { try await operation(); throw Failure("Expected \(expected)") }
        catch let error as YouTubeUnlockError { try require(error == expected, "Expected \(expected), received \(error)") }
    }
}

private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var handler: (@Sendable (URLRequest) throws -> (Int, Data))?
        var headers: [String: String]?
        var count = 0
    }
    private static let state = Mutex(State())
    static var count: Int { state.withLock { $0.count } }
    static func install(headers: [String: String]? = nil, _ handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) {
        state.withLock { $0 = State(handler: handler, headers: headers) }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { }
    override func startLoading() {
        let (handler, headers) = Self.state.withLock { value in value.count += 1; return (value.handler!, value.headers) }
        do {
            let (status, data) = try handler(request)
            let defaultHeaders = request.url?.host == "r1.googlevideo.com" ? ["Content-Type": "audio/mp4"] : [:]
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers ?? defaultHeaders)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}
