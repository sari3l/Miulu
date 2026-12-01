import Foundation

private nonisolated final class Calls: @unchecked Sendable {
    static let shared = Calls()
    private let lock = NSLock()
    private var names: [String] = []
    func add(_ name: String) { lock.withLock { names.append(name) } }
    func take() -> [String] { lock.withLock { defer { names = [] }; return names } }
}
actor DiskCacheFixture {
    private let name: String
    var bytes: Int64 = 0
    var failure = false
    init(_ name: String) { self.name = name }
    func configure(bytes: Int64 = 0, failure: Bool = false) { self.bytes = bytes; self.failure = failure }
    func diskUsage() throws -> Int64 { bytes }
    func clear() throws {
        Calls.shared.add(name)
        if failure { throw URLError(.cannotRemoveFile) }
        bytes = 0
    }
}
nonisolated enum RemoteArtworkCache { static let shared = DiskCacheFixture("remote") }
nonisolated enum PyncmdArtworkCache { static let shared = DiskCacheFixture("pyncmd") }
nonisolated enum LyricsContentCache { static let shared = DiskCacheFixture("lyrics") }
actor SimpleCacheFixture {
    private let name: String
    init(_ name: String) { self.name = name }
    func clear() { Calls.shared.add(name) }
}
nonisolated enum ArtworkBackdropPaletteProvider { static let shared = SimpleCacheFixture("palettes") }
nonisolated enum CatalogResponseCache { static let shared = SimpleCacheFixture("catalog") }
nonisolated enum CatalogPlaylistSnapshots {
    static func clear() async { Calls.shared.add("playlist") }
}
nonisolated enum ArtworkImagePipeline {
    static let shared = ArtworkImagePipelineFixture()
}
nonisolated struct ArtworkImagePipelineFixture: Sendable {
    func clear() { Calls.shared.add("pipeline") }
}
actor NeteaseMusicService {
    static let shared = NeteaseMusicService()
    func clearArtworkCache() { Calls.shared.add("artistArtwork") }
    func clearDetailCache() { Calls.shared.add("detail") }
}
actor ArtistCollaborationStore {
    static let shared = ArtistCollaborationStore()
    private var bytes: Int64 = 30
    func diskUsage() -> Int64 { bytes }
    func clear() throws { Calls.shared.add("graph"); bytes = 0 }
}

@main struct CacheStorageProbe {
    static func main() async throws {
        await RemoteArtworkCache.shared.configure(bytes: 10)
        await PyncmdArtworkCache.shared.configure(bytes: 20)
        await LyricsContentCache.shared.configure(bytes: 40)
        let size = try await MiuluCacheStorage.size()
        precondition(size == 100, "Storage accounting must include lyrics plus existing artwork/graph caches")
        let expected: Set<String> = ["remote", "pyncmd", "lyrics", "palettes", "catalog", "playlist", "pipeline", "artistArtwork", "detail", "graph"]
        try await MiuluCacheStorage.clear()
        precondition(Set(Calls.shared.take()) == expected, "Settings must clear every content consumer")
        let cleared = try await MiuluCacheStorage.size()
        precondition(cleared == 0)
        await RemoteArtworkCache.shared.configure(failure: true)
        do { try await MiuluCacheStorage.clear(); preconditionFailure("Clear swallowed its failure") }
        catch is URLError {}
        precondition(Set(Calls.shared.take()) == expected, "A failed cache must not prevent other consumers from clearing")
        await RemoteArtworkCache.shared.configure(bytes: 1)
        await LyricsContentCache.shared.configure(bytes: .max)
        do { _ = try await MiuluCacheStorage.size(); preconditionFailure("Size overflow must not wrap") }
        catch MiuluCacheStorageError.sizeOverflow {}
        print("PASS: cache settings include lyric bytes, clear all 10 cache consumers, preserve failures and reject size overflow")
    }
}
