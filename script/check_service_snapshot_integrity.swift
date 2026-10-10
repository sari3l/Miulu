import CryptoKit
import Darwin
import Foundation

// All provider methods, HTTP parsing and request crypto are production code.
// Only external storage and network IO are replaced; no real account is read.
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}
actor KeychainSessionStore {
    static let shared = KeychainSessionStore()
    private var stored: [CatalogSource: [String: String]] = [:]
    func configure(_ values: [String: String], for source: CatalogSource) { stored[source] = values }
    func load(for source: CatalogSource, mutationRevision: UInt64? = nil) throws -> [String: String]? { stored[source] }
    func save(_ values: [String: String], for source: CatalogSource, mutationRevision: UInt64) throws -> Bool { stored[source] = values; return true }
    func delete(for source: CatalogSource, mutationRevision: UInt64) throws -> Bool { stored[source] = nil; return true }
    func signOut(for source: CatalogSource, everywhere: Bool, mutationRevision: UInt64) throws { stored[source] = nil }
    func needsReconciliation(for source: CatalogSource, currentSession: [String: String]?) throws -> Bool { stored[source] != currentSession }
}

private nonisolated final class SnapshotTransportState: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [Data] = []
    private var requests: [Int] = []
    private var mutationTypes: [Int] = []
    private var fault: String?
    func configure(_ data: [Data]) { lock.withLock { responses = data; requests = []; mutationTypes = []; fault = nil } }
    func recordMutationType(_ type: Int) { lock.withLock { mutationTypes.append(type) } }
    func recordedMutationTypes() -> [Int] { lock.withLock { mutationTypes } }
    func take(offset: Int) -> Data? { lock.withLock {
        requests.append(offset)
        guard !responses.isEmpty else { fault = "Unexpected request beyond fixture"; return nil }
        return responses.removeFirst()
    } }
    func offsets() -> [Int] { lock.withLock { requests } }
    func failure() -> String? { lock.withLock { fault } }
}

private nonisolated final class SnapshotURLProtocol: URLProtocol, @unchecked Sendable {
    static let state = SnapshotTransportState()
    static let aesKey = SymmetricKey(data: Data([0xbd,0x30,0x5f,0x10,0xd0,0xff,0x74,0xb6,0xef,0x54,0xda,0xb8,0x35,0xb5,0xe1,0xcf]))
    static let responseKey: [UInt8] = [0x7a,0x3f,0x8c,0x1d,0x5e,0x9b,0x2f,0x0a,0x6c,0x4d,0x7e,0x8b,0x1f,0x3a,0x5c,0x9d,0x0e,0x2b,0x6f,0x4a,0x81]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let url = request.url else { throw URLError(.badURL) }
            let isQQ = url.host == "u.y.qq.com"
            guard (isQQ && url.path == "/cgi-bin/musics.fcg")
                || (url.host == "music.163.com" && ["/weapi/user/playlist", "/weapi/w/nuser/account/get", "/weapi/playlist/manipulate/tracks"].contains(url.path)) else {
                throw URLError(.unsupportedURL)
            }
            var offset = 0
            if isQQ {
                var body = request.httpBody
                if body == nil, let stream = request.httpBodyStream {
                    stream.open(); defer { stream.close() }
                    var bytes = Data(), buffer = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        guard count >= 0 else { throw URLError(.cannotDecodeRawData) }
                        if count == 0 { break }
                        bytes.append(buffer, count: count)
                    }
                    body = bytes
                }
                guard let body, let sealed = Data(base64Encoded: body) else { throw URLError(.cannotDecodeRawData) }
                let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: Self.aesKey)
                guard let root = try JSONSerialization.jsonObject(with: clear) as? [String: Any],
                      let envelope = root["req_0"] as? [String: Any],
                      let method = envelope["method"] as? String,
                      let parameters = envelope["param"] as? [String: Any] else { throw URLError(.cannotDecodeRawData) }
                if method == "uniform_get_Dissinfo" {
                    guard let begin = parameters["song_begin"] as? Int else { throw URLError(.cannotDecodeRawData) }
                    offset = begin
                } else if ["AddSonglist", "DelSonglist"].contains(method) {
                    guard let songs = parameters["v_songInfo"] as? [[String: Any]], let type = songs.first?["songType"] as? Int else {
                        throw URLError(.cannotDecodeRawData)
                    }
                    Self.state.recordMutationType(type)
                } else { throw URLError(.unsupportedURL) }
            }
            guard var data = Self.state.take(offset: offset) else { throw URLError(.resourceUnavailable) }
            if isQQ { data = Data(data.enumerated().map { $0.element ^ Self.responseKey[$0.offset % Self.responseKey.count] }) }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main private struct ServiceSnapshotIntegrityProbe {
    @MainActor private static var failures = 0
    @MainActor static func expect(_ condition: Bool, _ name: String) {
        if !condition { failures += 1 }
        print("\(condition ? "PASS" : "FAIL") \(name)")
    }
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SnapshotURLProtocol.self]
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }
    static func qqPage(_ ids: [Int], total: Int? = nil, more: Bool? = nil) throws -> Data {
        let songs: [[String: Any]] = ids.map { ["id": $0, "mid": "fixture-mid-\($0)", "title": "Song \($0)", "interval": 200] }
        var payload: [String: Any] = ["songlist": songs]
        if let total { payload["total_song_num"] = total }
        if let more { payload["hasMore"] = more }
        return try JSONSerialization.data(withJSONObject: ["code": 0, "req_0": ["code": 0, "data": payload]])
    }
    @MainActor static func rejectsQQ(_ name: String, pages: [Data]) async {
        SnapshotURLProtocol.state.configure(pages)
        do {
            _ = try await QQMusicService(session: session()).playlistTracks(id: "123")
            expect(false, name)
        } catch MusicServiceError.invalidResponse { expect(true, name) }
        catch { expect(false, "\(name) (unexpected \(error))") }
    }
    @MainActor static func mutationBindings() async throws {
        for source in [CatalogSource.qq, .netease] {
            func credential(_ owner: String, version: String) -> [String: String] {
                source == .qq ? ["musicid": owner, "musickey": "fixture-\(version)"] : ["MUSIC_U": "fixture-\(owner)-\(version)"]
            }
            func accountResponse(_ owner: String) -> [Data] {
                source == .netease ? [Data("{\"code\":200,\"profile\":{\"userId\":\(owner),\"nickname\":\"Fixture\"}}".utf8)] : []
            }
            await KeychainSessionStore.shared.configure(credential("1", version: "initial"), for: source)
            let service: any MusicSourceService = source == .qq ? QQMusicService(session: session()) : NeteaseMusicService(session: session())
            guard let mutation = service as? any MusicAccountPlaylistMutationService else {
                print("SKIP \(source.rawValue) bound mutation capability absent in before service source")
                continue
            }
            SnapshotURLProtocol.state.configure(accountResponse("1"))
            var context = try await mutation.playlistMutationContext(ownerAccountID: "\(source.rawValue):1")
            do {
                _ = try await mutation.playlistMutationContext(ownerAccountID: "\(source.rawValue):999")
                expect(false, "\(source.rawValue) rejects mutation context for another owner")
            } catch is CancellationError { expect(true, "\(source.rawValue) rejects mutation context for another owner") }
            for owner in ["1", "2"] {
                await KeychainSessionStore.shared.configure(credential(owner, version: "reload-\(owner)"), for: source)
                _ = try await service.reloadStoredSession()
                SnapshotURLProtocol.state.configure([])
                do {
                    try await mutation.addTrack(id: "7", providerType: 12, to: "3", context: context)
                    expect(false, "\(source.rawValue) stale context add rejected after reload owner \(owner)")
                } catch is CancellationError { expect(true, "\(source.rawValue) stale context add rejected after reload owner \(owner)") }
                do {
                    try await mutation.removeTrack(id: "7", providerType: 12, from: "3", context: context)
                    expect(false, "\(source.rawValue) stale context remove rejected after reload owner \(owner)")
                } catch is CancellationError { expect(true, "\(source.rawValue) stale context remove rejected after reload owner \(owner)") }
                expect(SnapshotURLProtocol.state.offsets().isEmpty && SnapshotURLProtocol.state.failure() == nil,
                       "\(source.rawValue) rejected stale context before sending mutation HTTP (owner \(owner))")
                SnapshotURLProtocol.state.configure(accountResponse(owner))
                context = try await mutation.playlistMutationContext(ownerAccountID: "\(source.rawValue):\(owner)")
                let success = source == .qq ? "{\"code\":0,\"req_0\":{\"code\":0,\"data\":{}}}" : "{\"code\":200}"
                SnapshotURLProtocol.state.configure([Data(success.utf8), Data(success.utf8)])
                try await mutation.addTrack(id: "7", providerType: 12, to: "3", context: context)
                try await mutation.removeTrack(id: "7", providerType: 12, from: "3", context: context)
                expect(SnapshotURLProtocol.state.offsets().count == 2 && SnapshotURLProtocol.state.failure() == nil,
                       "\(source.rawValue) fresh context can add and remove (owner \(owner))")
                if source == .qq { expect(SnapshotURLProtocol.state.recordedMutationTypes() == [12,12], "QQ bound add/remove preserve providerType") }
            }
        }
    }
    @MainActor static func main() async throws {
        SnapshotURLProtocol.state.configure(try [qqPage(Array(1...100), total: 250, more: true), qqPage(Array(101...200), total: 250, more: true), qqPage(Array(201...250), total: 250, more: false)])
        let tracks = try await QQMusicService(session: session()).playlistTracks(id: "123")
        expect(tracks.map(\.catalogID) == (1...250).map(String.init), "QQ capped short pages return all 250 valid tracks in order (actual \(tracks.count))")
        expect(SnapshotURLProtocol.state.offsets() == [0,100,200], "QQ continues at actual received offsets 0/100/200")
        await rejectsQQ("QQ rejects premature hasMore=false against total", pages: try [qqPage(Array(1...100), total: 250, more: false)])
        await rejectsQQ("QQ rejects empty page while total remains", pages: try [qqPage(Array(1...100), total: 250, more: true), qqPage([], total: 250, more: true)])
        let repeated = try qqPage(Array(1...100), total: 250, more: true)
        await rejectsQQ("QQ rejects replayed short page", pages: [repeated, repeated])
        await rejectsQQ("QQ rejects hasMore=true after declared total", pages: try [qqPage(Array(1...100), total: 100, more: true)])
        SnapshotURLProtocol.state.configure(try [qqPage(Array(1...100), total: 150), qqPage(Array(101...150), total: 150)])
        let totalOnly = try await QQMusicService(session: session()).playlistTracks(id: "123")
        expect(totalOnly.count == 150 && SnapshotURLProtocol.state.offsets() == [0,100], "QQ total alone overrides short-page heuristic")
        SnapshotURLProtocol.state.configure(try [qqPage([1,1,2])])
        let duplicates = try await QQMusicService(session: session()).playlistTracks(id: "123")
        expect(duplicates.map(\.catalogID) == ["1","1","2"], "QQ metadata-free short page remains compatible and retains duplicate members")
        SnapshotURLProtocol.state.configure(try [qqPage([], total: 0, more: false)])
        let empty = try await QQMusicService(session: session()).playlistTracks(id: "123")
        expect(empty.isEmpty, "QQ explicit empty playlist remains valid")

        let account = MusicSourceAccount(source: .netease, userID: "123", nickname: "Fixture", avatarURL: nil)
        for raw in ["{}", "{\"code\":200}", "{\"code\":200,\"playlist\":null}", "{\"code\":\"301\"}", "{\"code\":\"301\",\"playlist\":[]}", "{\"code\":200,\"playlist\":[{}]}", "{\"code\":200,\"playlist\":[{\"id\":0}]}"] {
            await KeychainSessionStore.shared.configure(["MUSIC_U":"local-fixture-credential"], for: .netease)
            SnapshotURLProtocol.state.configure([Data(raw.utf8)])
            do {
                let result = try await NeteaseMusicService(session: session()).playlists(for: account)
                expect(false, "NetEase rejects malformed account snapshot \(raw) (actual count \(result.count))")
            } catch MusicServiceError.invalidResponse { expect(true, "NetEase rejects malformed account snapshot \(raw)") }
            catch { expect(false, "NetEase malformed snapshot unexpected error: \(error)") }
        }
        for raw in ["{\"code\":200,\"playlist\":[]}", "{\"code\":\"200\",\"playlist\":[]}"] {
            await KeychainSessionStore.shared.configure(["MUSIC_U":"local-fixture-credential"], for: .netease)
            SnapshotURLProtocol.state.configure([Data(raw.utf8)])
            let result = try await NeteaseMusicService(session: session()).playlists(for: account)
            expect(result.isEmpty, "NetEase explicit successful empty list remains valid (\(raw))")
        }
        await KeychainSessionStore.shared.configure(["MUSIC_U":"local-fixture-credential"], for: .netease)
        SnapshotURLProtocol.state.configure([Data("{\"code\":200,\"playlist\":[{\"id\":7,\"name\":\"Seven\"},{\"id\":3,\"name\":\"Three\"}]}".utf8)])
        let ordered = try await NeteaseMusicService(session: session()).playlists(for: account)
        expect(ordered.map(\.externalID) == ["7","3"], "NetEase valid snapshots retain provider order")
        try await mutationBindings()
        guard failures == 0 else { exit(1) }
        print("PASS production service snapshot integrity (no live network or Keychain)")
    }
}
