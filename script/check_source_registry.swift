import Foundation
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}
actor FixtureSource: MusicCatalogSourceService, MusicOfficialPlaybackService {
    let source: CatalogSource
    private(set) var requests = 0
    init(_ source: CatalogSource) { self.source = source }
    func search(_ query: String, page: Int, limit: Int) -> [MusicTrackSnapshot] { requests += 1; return [] }
    func streamURL(for request: CatalogPlaybackRequest) -> URL { URL(string: "https://example.invalid/audio")! }
}
@main struct RegistryProbe {
    static func main() async throws {
        let future = CatalogSource(rawValue: "future-service")!
        let qq = FixtureSource(.qq), netease = FixtureSource(.netease), extra = FixtureSource(future)
        let registry = MusicSourceRegistry(services: [.netease: netease, future: extra, .qq: qq])
        precondition(registry.catalogSources == [.qq, .netease, future])
        precondition(registry.accountSources.isEmpty, "Capabilities are independent from source identity")
        precondition(registry.officialPlaybackService(for: future) != nil)
        let disabled = MusicSourceRegistry(services: [.qq: qq, .netease: netease], enabledSources: [.netease])
        precondition(disabled.catalogSources == [.netease] && disabled.catalogService(for: .qq) == nil)
        precondition(disabled.officialPlaybackService(for: .qq) == nil)
        let calls = await qq.requests
        precondition(calls == 0, "Looking up mappings or disabling a source must not call it")
        let data = try JSONEncoder().encode(CatalogEntityID(source: future, kind: .artist, providerID: "original"))
        let restored = try JSONDecoder().decode(CatalogEntityID.self, from: data)
        precondition(restored.source == future && restored.providerID == "original")
        print("PASS: adapter registration, capability routing, internal priority, disabled sources and unknown-source identity preservation")
    }
}
