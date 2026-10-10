import Darwin
import Foundation

nonisolated enum CatalogSource: String, Codable, Sendable { case netease, qq, joox }
nonisolated enum MusicServiceError: Error { case sourceUnavailable, invalidResponse }
nonisolated struct MusicTrackSnapshot: Codable, Sendable, Equatable { let id: String; let source: CatalogSource }
nonisolated struct MusicAlbumSnapshot: Codable, Sendable { let id: String }
nonisolated struct MusicCatalogPage<Item: Codable & Sendable>: Codable, Sendable {
    let items: [Item]; let page: Int; let pageSize: Int; let totalCount: Int?; let hasMore: Bool
}
nonisolated struct MusicArtistContent: Codable, Sendable {
    let tracks: MusicCatalogPage<MusicTrackSnapshot>; let albums: MusicCatalogPage<MusicAlbumSnapshot>
}
nonisolated struct FixtureSong: Codable, Sendable { let id: Int }
nonisolated struct NeteaseArtistDetailResponse: Decodable, Sendable { let hotSongs: [FixtureSong]? }
nonisolated struct NeteaseArtistAlbumsResponse: Decodable, Sendable { let hotAlbums: [FixtureSong]?; let more: Bool? }
nonisolated struct NeteaseAlbumDetailResponse: Decodable, Sendable { let songs: [FixtureSong]? }

nonisolated struct CatalogEntityID {
    enum Kind { case album, artist }
    let source: CatalogSource
    let kind: Kind
    let providerID: String
}
nonisolated struct MusicArtistSnapshot {
    static func isProviderIdentity(_ id: CatalogEntityID) -> Bool { id.kind == .artist }
}
nonisolated enum ArtistCollaborationStore {
    static let shared = Recorder()
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var generation = UUID()
        private var ids: [String] = []
        func recordingGeneration() -> UUID { lock.withLock { generation } }
        func reset() { lock.withLock { generation = UUID(); ids = [] } }
        func recordedIDs() -> [String] { lock.withLock { ids } }
        func recordInBackground(_ tracks: [MusicTrackSnapshot], ifGeneration expected: UUID? = nil) {
            lock.withLock {
                guard expected == nil || expected == generation else { return }
                ids += tracks.map(\.id)
            }
        }
    }
}
nonisolated protocol CatalogFixtureService: Sendable {
    func albumTracks(id: String, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot>
    func artistContent(id: String, page: Int, limit: Int) async throws -> MusicArtistContent
}
nonisolated struct FixtureRegistry {
    let source: any CatalogFixtureService
    var sourceID: CatalogSource = .netease
    func catalogDetailService(for source: CatalogSource) -> (any CatalogFixtureService)? { source == sourceID ? self.source : nil }
}

// A public provider has no session revision or inner snapshot loader to cancel
// on settings clear. The real facade methods must enforce their own boundary.
actor PublicNetworkFixture: CatalogFixtureService {
    private let session: URLSession
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FacadeURLProtocol.self]
        session = URLSession(configuration: configuration)
    }
    func albumTracks(id: String, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        let (data, _) = try await session.data(from: URL(string: "https://fixture.invalid/album/\(id)")!)
        return try JSONDecoder().decode(MusicCatalogPage<MusicTrackSnapshot>.self, from: data)
    }
    func artistContent(id: String, page: Int, limit: Int) async throws -> MusicArtistContent {
        let (data, _) = try await session.data(from: URL(string: "https://fixture.invalid/artist/\(id)")!)
        let tracks = try JSONDecoder().decode(MusicCatalogPage<MusicTrackSnapshot>.self, from: data)
        return MusicArtistContent(tracks: tracks, albums: .init(items: [], page: page, pageSize: limit, totalCount: 0, hasMore: false))
    }
}

nonisolated final class FacadeTransportState: @unchecked Sendable {
    private let lock = NSLock()
    private var blocked: FacadeURLProtocol?
    private var calls = 0
    func reset() { lock.withLock { precondition(blocked == nil); calls = 0 } }
    func start(_ request: FacadeURLProtocol) -> Bool {
        lock.withLock {
            calls += 1
            if calls == 1 { blocked = request; return false }
            return true
        }
    }
    func count() -> Int { lock.withLock { calls } }
    func release() {
        let pending = lock.withLock { let value = blocked; blocked = nil; return value }
        pending?.complete("old")
    }
}
nonisolated final class FacadeURLProtocol: URLProtocol, @unchecked Sendable {
    static let state = FacadeTransportState()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { if Self.state.start(self) { complete("new") } }
    override func stopLoading() {}
    func complete(_ id: String) {
        let page = MusicCatalogPage(items: [MusicTrackSnapshot(id: id, source: .joox)], page: 1, pageSize: 50, totalCount: 1, hasMore: false)
        let data = try! JSONEncoder().encode(page)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

actor FixtureEndpoint {
    private var counts: [String: Int] = [:]
    private(set) var active = 0
    private(set) var peak = 0
    private(set) var cancelled = 0
    func count(_ path: String) -> Int { counts[path, default: 0] }
    func request(_ path: String, offset: Int, limit: Int) async throws -> Data {
        counts[path, default: 0] += 1
        active += 1; peak = max(peak, active)
        defer { active -= 1 }
        do { try await Task.sleep(for: .milliseconds(60)) }
        catch { cancelled += 1; throw error }
        let key = path.contains("/artist/albums/") ? "hotAlbums" : path.contains("/v1/artist/") ? "hotSongs" : "songs"
        let ids = key == "hotAlbums" ? Array(offset..<min(offset + limit, 120)) : Array(0..<500)
        return try JSONSerialization.data(withJSONObject: [key: ids.map { ["id": $0] }, "more": offset + limit < 120])
    }
}

actor LoaderCalls {
    private(set) var calls = 0
    private(set) var cancelled = 0
    func load(_ value: Int, milliseconds: Int = 60, ignoreCancellation: Bool = false) async throws -> Int {
        calls += 1
        do { try await Task.sleep(for: .milliseconds(milliseconds)) }
        catch { cancelled += 1; if !ignoreCancellation { throw error } }
        return value
    }
}

@main struct CatalogCacheProbe {
    static func facadeClearRaces() async throws {
        var failures = 0
        for artist in [false, true] {
            for loadNewBeforeOld in [false, true] {
                await CatalogResponseCache.shared.clear()
                FacadeURLProtocol.state.reset()
                let facade = CatalogFacade(registry: FixtureRegistry(source: PublicNetworkFixture(), sourceID: .joox))
                let entity = CatalogEntityID(source: .joox, kind: artist ? .artist : .album, providerID: "public")
                let load: @Sendable () async throws -> String? = {
                    if artist { return try await facade.artistContent(for: entity, page: 1, limit: 50).tracks.items.first?.id }
                    return try await facade.albumTracks(for: entity, page: 1, limit: 50).items.first?.id
                }
                let old = Task { try await load() }
                for _ in 0..<400 {
                    if FacadeURLProtocol.state.count() == 1 { break }
                    try await Task.sleep(for: .milliseconds(5))
                }
                precondition(FacadeURLProtocol.state.count() == 1, "Expected suspended HTTP request")
                await CatalogResponseCache.shared.clear()
                ArtistCollaborationStore.shared.reset()
                if loadNewBeforeOld { _ = try await load() }
                FacadeURLProtocol.state.release()
                _ = try await old.value
                let current = try await load()
                let passed = current == "new" && FacadeURLProtocol.state.count() == 2
                if !passed { failures += 1 }
                print("\(passed ? "PASS" : "FAIL") facade \(artist ? "artist" : "album") clear \(loadNewBeforeOld ? "preserves newer response" : "prevents late repopulation"): value=\(current ?? "nil"), requests=\(FacadeURLProtocol.state.count())")
                let graphIDs = ArtistCollaborationStore.shared.recordedIDs()
                let graphPassed = graphIDs == ["new"]
                if !graphPassed { failures += 1 }
                print("\(graphPassed ? "PASS" : "FAIL") facade \(artist ? "artist" : "album") graph side effects after clear: \(graphIDs)")
            }
        }
        if failures > 0 { exit(1) }
    }
    static func main() async throws {
        let fixture = NeteaseFixture()
        let start = Date()
        var songIDs: [String] = []
        for page in 1...10 {
            let result = try await fixture.albumTracks(id: "1", page: page, limit: 50)
            songIDs += result.items.map(\.id)
            precondition(result.totalCount == 500 && result.hasMore == (page < 10))
        }
        let albumCalls = await fixture.endpoint.count("/v1/album/1")
        precondition(albumCalls == 1 && songIDs == (0..<500).map(String.init), "Full album response must load once across ten pages")
        print("PASS album 500 tracks / 10 pages: \(albumCalls) request, \(Int(Date().timeIntervalSince(start) * 1000))ms, order/total/hasMore preserved")

        let artist = NeteaseFixture()
        for page in 1...3 {
            let result = try await artist.artistContent(id: "2", page: page, limit: 50)
            precondition(result.tracks.items.map(\.id) == ((page - 1) * 50..<page * 50).map(String.init))
            precondition(result.albums.items.first?.id == String((page - 1) * 50))
        }
        let hotCalls = await artist.endpoint.count("/v1/artist/2")
        let albumPageCalls = await artist.endpoint.count("/artist/albums/2")
        let peak = await artist.endpoint.peak
        precondition(hotCalls == 1 && albumPageCalls == 3 && peak == 2)
        print("PASS artist hot songs: 1 request for 3 pages; album pages: 3; independent peak requests: \(peak)")
        await fixture.changeSession()
        _ = try await fixture.albumTracks(id: "1", page: 1, limit: 50)
        let changedCalls = await fixture.endpoint.count("/v1/album/1")
        precondition(changedCalls == 2, "Session revision must not reuse the old snapshot")
        let late = Task { try await fixture.albumTracks(id: "7", page: 1, limit: 50) }
        try await Task.sleep(for: .milliseconds(15))
        await fixture.changeSession()
        do { _ = try await late.value; preconditionFailure("Old session result escaped") } catch is CancellationError {}
        _ = try await fixture.albumTracks(id: "7", page: 1, limit: 50)
        let lateCalls = await fixture.endpoint.count("/v1/album/7")
        precondition(lateCalls == 2)
        await fixture.replaceCredential("local-fixture-A")
        _ = try await fixture.albumTracks(id: "1", page: 1, limit: 50)
        await fixture.replaceCredential("local-fixture-B")
        _ = try await fixture.albumTracks(id: "1", page: 1, limit: 50)
        let credentialCalls = await fixture.endpoint.count("/v1/album/1")
        precondition(credentialCalls == 4, "Restore/QR credential changes must invalidate snapshots even without a revision increment")
        let credentialLate = Task { try await fixture.albumTracks(id: "8", page: 1, limit: 50) }
        try await Task.sleep(for: .milliseconds(15)); await fixture.replaceCredential("local-fixture-C")
        do { _ = try await credentialLate.value; preconditionFailure("Pre-login anonymous response escaped") } catch is CancellationError {}
        print("PASS Netease account revision and credential identity isolation; stale completion rejection")

        let facadeSource = NeteaseFixture()
        let facade = CatalogFacade(registry: FixtureRegistry(source: facadeSource))
        let numericAlbumID = CatalogEntityID(source: .netease, kind: .album, providerID: "91")
        _ = try await facade.albumTracks(for: numericAlbumID, page: 1, limit: 50)
        _ = try await facade.albumTracks(for: numericAlbumID, page: 1, limit: 50)
        await facadeSource.replaceCredential("fixture-facade-account")
        _ = try await facade.albumTracks(for: numericAlbumID, page: 1, limit: 50)
        let facadeAlbumCalls = await facadeSource.endpoint.count("/v1/album/91")
        precondition(facadeAlbumCalls == 2, "Outer facade page cache must use provider credential context")
        let artistID = CatalogEntityID(source: .netease, kind: .artist, providerID: "92")
        _ = try await facade.artistContent(for: artistID, page: 1, limit: 20)
        _ = try await facade.artistContent(for: artistID, page: 1, limit: 20)
        await facadeSource.changeSession()
        _ = try await facade.artistContent(for: artistID, page: 1, limit: 20)
        let facadeArtistCalls = await facadeSource.endpoint.count("/v1/artist/92")
        precondition(facadeArtistCalls == 2)
        print("PASS actual MusicCatalogService facade page-cache hits and provider context isolation")

        let shared = NeteaseFixture()
        let first = Task { try await shared.albumTracks(id: "3", page: 1, limit: 50) }
        let second = Task { try await shared.albumTracks(id: "3", page: 2, limit: 50) }
        try await Task.sleep(for: .milliseconds(20)); first.cancel()
        do { _ = try await first.value; preconditionFailure("Canceled consumer returned") } catch is CancellationError {}
        let surviving = try await second.value
        let sharedCalls = await shared.endpoint.count("/v1/album/3")
        precondition(surviving.items.first?.id == "50" && sharedCalls == 1)
        let last = Task { try await shared.albumTracks(id: "4", page: 1, limit: 50) }
        try await Task.sleep(for: .milliseconds(15)); last.cancel()
        do { _ = try await last.value; preconditionFailure("Canceled last consumer returned") } catch is CancellationError {}
        let canceledRequests = await shared.endpoint.cancelled
        precondition(canceledRequests == 1)
        print("PASS same-album coalescing, one canceled consumer preserved the other, last consumer canceled endpoint")

        let namespace = UUID()
        let keyA = CatalogPlaylistSnapshots.Key(namespace: namespace, source: .netease, playlistID: "1", contextID: "accountA:1", isPublic: true)
        let keyB = CatalogPlaylistSnapshots.Key(namespace: namespace, source: .netease, playlistID: "1", contextID: "accountB:2", isPublic: true)
        let calls = LoaderCalls()
        let playlistA = try await CatalogPlaylistSnapshots.value(for: keyA) {
            _ = try await calls.load(1)
            return [.init(id: "A", source: .netease), .init(id: "A", source: .netease)]
        }
        let hit = try await CatalogPlaylistSnapshots.value(for: keyA) { preconditionFailure("Cache miss") }
        let playlistB = try await CatalogPlaylistSnapshots.value(for: keyB) { [.init(id: "B", source: .netease)] }
        precondition(playlistA.count == 1 && hit == playlistA && playlistB.first?.id == "B")
        let refreshed = try await CatalogPlaylistSnapshots.value(for: keyA, forceRefresh: true) { [.init(id: "newA", source: .netease)] }
        precondition(refreshed.first?.id == "newA")
        let invalidKey = CatalogPlaylistSnapshots.Key(namespace: namespace, source: .qq, playlistID: "1", contextID: "accountA:1", isPublic: true)
        do {
            _ = try await CatalogPlaylistSnapshots.value(for: invalidKey) { [.init(id: "bad", source: .netease)] }
            preconditionFailure("Wrong provider accepted")
        } catch MusicServiceError.invalidResponse {}
        let valid = try await CatalogPlaylistSnapshots.value(for: invalidKey) { [.init(id: "qq", source: .qq)] }
        precondition(valid.first?.id == "qq")
        await CatalogPlaylistSnapshots.clear()
        let cleared = try await CatalogPlaylistSnapshots.value(for: keyA) { [.init(id: "cleared", source: .netease)] }
        precondition(cleared.first?.id == "cleared")
        print("PASS playlist account/provider isolation, deduplication, hit, force refresh, error retry and clear")

        let cache = CatalogSnapshotLoader<String, Int>(maximumCost: 2, maximumEntries: 2, cost: { _ in 1 })
        let blocked = LoaderCalls()
        let old = Task { try await cache.value(for: "old") { try await blocked.load(1, ignoreCancellation: true) } }
        try await Task.sleep(for: .milliseconds(15)); await cache.clear()
        do { _ = try await old.value; preconditionFailure("Cleared generation escaped") } catch is CancellationError {}
        let afterClear = try await cache.value(for: "old") { 2 }
        precondition(afterClear == 2)
        _ = try await cache.value(for: "second") { 3 }
        _ = try await cache.value(for: "third") { 4 }
        let evicted = try await cache.value(for: "old") { 5 }
        precondition(evicted == 5)
        print("PASS clear cancels stale generation even if endpoint ignores cancel; bounded LRU eviction")
        let staleRefresh = Task { try await cache.value(for: "refresh") { try await blocked.load(6, ignoreCancellation: true) } }
        try await Task.sleep(for: .milliseconds(15))
        let replacement = try await cache.value(for: "refresh", forceRefresh: true) { 7 }
        do { _ = try await staleRefresh.value; preconditionFailure("Pre-refresh result escaped") } catch is CancellationError {}
        let current = try await cache.value(for: "refresh") { 8 }
        precondition(replacement == 7 && current == 7)
        let expiring = CatalogSnapshotLoader<String, Int>(maximumCost: 1, lifetime: 0.005, cost: { $0 })
        _ = try await expiring.value(for: "ttl") { 1 }
        try await Task.sleep(for: .milliseconds(15))
        let expired = try await expiring.value(for: "ttl") { 2 }
        let oversized = try await expiring.value(for: "ttl") { 3 }
        precondition(expired == 2 && oversized == 3, "Expired and over-budget values must not persist")
        print("PASS force refresh defeats late old generation; TTL expiration and oversized-value rejection")
        try await facadeClearRaces()
    }
}
