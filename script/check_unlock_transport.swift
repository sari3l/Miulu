import Foundation
import Synchronization

nonisolated enum CatalogSource: String, Sendable { case mock, netease, qq, joox, spotify, appleMusic }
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
    let title = ""
    let artists: [String] = []
    let album = ""
    let duration: TimeInterval = 0
}

@main
struct UnlockTransportProbe {
    static let emptyStream = #"{"url":"","br":-1,"size":0}"#
    static let validStream = #"{"url":"https://audio.example/recording.mp3","br":320,"size":9000000}"#

    static func main() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PyncmdClient(session: session)

        FixtureProtocol.install { request in
            try require(parameters(request)["types"] == "search" && request.timeoutInterval == 3,
                        "Health checks must use the bounded API probe")
            return "[]"
        }
        try await client.checkService()
        try require(FixtureProtocol.requests.count == 1, "Health checks must not resolve an audio URL")
        FixtureProtocol.install { _ in "<html>portal</html>" }
        do { try await client.checkService(); throw ProbeError("HTML was accepted as a healthy API") }
        catch PyncmdError.serviceUnavailable, PyncmdError.invalidResponse { }

        FixtureProtocol.install { request in
            try require(parameters(request)["id"] == "a+b/c==&x%2B", "PHP decoding corrupted the provider ID")
            try require(request.value(forHTTPHeaderField: "Cookie") == nil, "Account cookies reached unlock")
            return validStream
        }
        let direct = try await client.stream(source: .joox, id: "a+b/c==&x%2B", bitrate: 320)
        try require(direct.bitrate == 320 && direct.size == 9_000_000, "Valid response rejected")

        FixtureProtocol.install { request in
            try require(parameters(request)["name"] == "C++ A+B", "PHP decoding corrupted the search text")
            return "[]"
        }
        _ = try await client.search("C++ A+B", source: .joox, limit: 10)

        let query = UnblockQuery(Track(source: .qq, playbackID: "private-qq-id", name: "夜曲",
                                      artistNames: ["周杰伦"], albumName: "十一月的萧邦", duration: 226))
        FixtureProtocol.install { request in
            let params = parameters(request)
            try require(params["source"] == "joox", "QQ IDs must not be sent to a third-party provider")
            if params["types"] == "search" {
                return #"[{"id":"live","name":"夜曲 (Live)","artist":["周杰倫"],"album":"十一月的蕭邦"},{"id":"empty+id==","name":"夜曲","artist":["周杰倫"],"album":"十一月的蕭邦"},{"id":"empty+id==","name":"夜曲","artist":["周杰倫"],"album":"十一月的蕭邦"},{"id":"good","name":"夜曲","artist":["周杰倫"],"album":"十一月的蕭邦"}]"#
            }
            switch params["id"] {
            case "empty+id==": return emptyStream
            case "good": return validStream
            default: throw ProbeError("A mismatched or private ID reached audio resolution")
            }
        }
        _ = try await UnblockService.resolve(query, bitrate: 320, client: client)
        try require(FixtureProtocol.requests.count == 3, "Did not skip duplicate/unmatched candidates or continue after an empty stream")

        FixtureProtocol.install { request in
            if parameters(request)["types"] == "search" {
                return #"[{"id":"empty","name":"夜曲","artist":["周杰倫"],"album":"十一月的蕭邦"}]"#
            }
            return emptyStream
        }
        do {
            _ = try await UnblockService.resolve(query, client: client)
            throw ProbeError("An empty upstream URL was accepted")
        } catch UnblockService.ResolutionError.sourceFailed(let source, let reason) {
            try require(source == .joox && reason == PyncmdError.streamUnavailable.localizedDescription,
                        "Lost the actual source or stream failure reason")
        }

        FixtureProtocol.install { _ in "[]" }
        do {
            _ = try await UnblockService.resolve(query, client: client)
            throw ProbeError("No-match must not be reported as a transport failure")
        } catch UnblockService.ResolutionError.noMatchingRecording { }

        FixtureProtocol.install { _ in throw URLError(.cancelled) }
        do {
            _ = try await UnblockService.resolve(query, client: client)
            throw ProbeError("Cancellation was swallowed")
        } catch is CancellationError { }
        try require(FixtureProtocol.requests.count == 1, "Cancellation continued issuing requests")
        try await verifyAppleMusicLyrics(client)
        print("Unlock transport: query encoding, recording matching, Apple Music lyrics, fallback, errors and cancellation passed")
    }

    static func verifyAppleMusicLyrics(_ client: PyncmdClient) async throws {
        let query = UnblockLyricsQuery(source: .appleMusic, lyricID: "private-apple-id",
            playbackID: "private-apple-id", title: "Nocturne", artists: ["Jay Chou"],
            album: "November's Chopin", duration: 229)
        FixtureProtocol.install { request in
            let params = parameters(request)
            try require(params["source"] == "joox", "Unexpected first lyric catalog")
            try require(params["id"] != "private-apple-id" && request.value(forHTTPHeaderField: "Cookie") == nil,
                        "Apple IDs or account cookies reached lyric fallback")
            if params["types"] == "search" {
                try require(params["name"] == "Nocturne Jay Chou", "Missing recording metadata in search")
                return #"[{"id":"live","name":"Nocturne (Live)","artist":["Jay Chou"],"album":"November's Chopin"},{"id":"cover","name":"Nocturne","artist":["Other Artist"],"album":"November's Chopin"},{"id":"wrong-version","name":"Nocturne","artist":["Jay Chou"],"album":"Live Album"},{"id":"wrong-duration","name":"Nocturne","artist":["Jay Chou"],"album":"November's Chopin","extra_data":{"duration":300}},{"id":"empty","lyric_id":"empty-lyrics","name":"Nocturne","artist":["Jay Chou"],"album":"November's Chopin"},{"id":"duplicate","lyric_id":"empty-lyrics","name":"Nocturne","artist":["Jay Chou"],"album":"November's Chopin"},{"id":"song-id","lyric_id":"lyrics+id==","name":"Nocturne","artist":["Jay Chou"],"album":"November's Chopin"}]"#
            }
            try require(params["types"] == "lyric", "Lyric lookup must not request audio")
            switch params["id"] {
            case "empty-lyrics": return #"{"lyric":"  ","tlyric":""}"#
            case "lyrics+id==": return #"{"lyric":" [00:01]Fixture original ","tlyric":" [00:01]Fixture translation "}"#
            default: throw ProbeError("A mismatched recording or playback ID reached lyric fetch")
            }
        }
        let result = try await UnblockService.resolveLyrics(query, client: client)
        try require(result?.original == "[00:01]Fixture original" && result?.translated == "[00:01]Fixture translation",
                    "Original lyrics or translation were lost")
        try require(FixtureProtocol.requests.count == 3, "Empty lyrics, duplicates or mismatched recordings were mishandled")

        // A catalog failure must still allow a matching recording in the next catalog.
        FixtureProtocol.install { request in
            let params = parameters(request)
            if params["source"] == "joox" { throw URLError(.timedOut) }
            try require(params["source"] == "netease", "Missing second lyric catalog")
            if params["types"] == "search" {
                return #"[{"id":"netease-id","name":"Nocturne","artist":["Jay Chou"],"album":"November's Chopin"}]"#
            }
            try require(params["types"] == "lyric" && params["id"] == "netease-id",
                        "Missing lyric-ID fallback or audio was requested")
            return #"{"lyric":"[00:01]Fallback","tlyric":""}"#
        }
        let fallback = try await UnblockService.resolveLyrics(query, client: client)
        try require(fallback?.original == "[00:01]Fallback" && fallback?.translated == nil,
                    "Catalog failover or empty translation failed")

        FixtureProtocol.install { _ in "[]" }
        let missing = try await UnblockService.resolveLyrics(query, client: client)
        try require(missing == nil && FixtureProtocol.requests.count == 2, "No match must return unavailable")
        let incomplete = UnblockLyricsQuery(source: .appleMusic, lyricID: nil, playbackID: "private-apple-id")
        FixtureProtocol.install { _ in throw ProbeError("An incomplete recording should not be searched") }
        let incompleteResult = try await UnblockService.resolveLyrics(incomplete, client: client)
        try require(incompleteResult == nil && FixtureProtocol.requests.isEmpty, "Incomplete metadata caused a broad match")

        FixtureProtocol.install { _ in throw URLError(.cancelled) }
        do {
            _ = try await UnblockService.resolveLyrics(query, client: client)
            throw ProbeError("Lyric cancellation was swallowed")
        } catch is CancellationError { }
        try require(FixtureProtocol.requests.count == 1, "Cancelled lyrics continued searching")

        // Existing direct lyric IDs retain their source and bypass recording search.
        FixtureProtocol.install { request in
            let params = parameters(request)
            try require(params["source"] == "joox" && params["types"] == "lyric" && params["id"] == "direct-lyric",
                        "Existing direct lyrics changed route or ID")
            return #"{"lyric":"[00:01]Direct","tlyric":""}"#
        }
        _ = try await UnblockService.resolveLyrics(
            UnblockLyricsQuery(source: .joox, lyricID: "direct-lyric", playbackID: "direct-song"), client: client)
        try require(FixtureProtocol.requests.count == 1, "Direct lyric lookup issued extra requests")
    }

    /// Model PHP's application/x-www-form-urlencoded decoding, not Swift's
    /// URLComponents decoding which preserves literal '+' and hid this bug.
    static func parameters(_ request: URLRequest) -> [String: String] {
        let rawQuery = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.percentEncodedQuery ?? ""
        let components = URLComponents(string: "https://fixture/?" + rawQuery.replacingOccurrences(of: "+", with: "%20"))!
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw ProbeError(message) }
    }
}

private struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var handler: (@Sendable (URLRequest) throws -> String)?
        var requests: [URLRequest] = []
    }
    private static let state = Mutex(State())

    static func install(_ handler: @escaping @Sendable (URLRequest) throws -> String) {
        state.withLock { $0 = State(handler: handler) }
    }

    static var requests: [URLRequest] { state.withLock { $0.requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { }

    override func startLoading() {
        let handler = Self.state.withLock { state in
            state.requests.append(request)
            return state.handler!
        }
        do {
            let data = Data(try handler(request).utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                           httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}
