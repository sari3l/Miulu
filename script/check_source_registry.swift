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
actor FixtureNativeSource: MusicCatalogSourceService, MusicNativePlaybackService, MusicSystemAccountService {
    let source = CatalogSource.appleMusic
    func search(_ query: String, page: Int, limit: Int) -> [MusicTrackSnapshot] { [] }
    func nativePlaybackID(for request: CatalogPlaybackRequest) -> String { request.playbackID }
    func restoreSystemAccount() -> MusicSourceAccount? { nil }
}
@main struct RegistryProbe {
    @MainActor static func main() async throws {
        let suite = "miulu-experiments-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // Existing channel preferences must not bypass the new Labs opt-in.
        defaults.set(true, forKey: "unlock.channel.youtube.enabled")
        let experiments = MusicExperimentStore(defaults: defaults)
        precondition(!experiments.appleMusicEnabled && !experiments.youtubeMusicEnabled)
        let access = experiments.access
        let gated = MusicSourceRegistry(services: [.qq: FixtureSource(.qq), .appleMusic: FixtureNativeSource()],
            isSourceEnabled: { $0 != .appleMusic || access.isEnabled(.appleMusic) })
        precondition(gated.registeredSources.contains(.appleMusic) && gated.catalogSources == [.qq])
        precondition(gated.catalogService(for: .appleMusic) == nil
                     && gated.nativePlaybackService(for: .appleMusic) == nil
                     && gated.systemAccountService(for: .appleMusic) == nil)
        var changes = 0
        experiments.onChange = { _ in changes += 1 }
        experiments.setEnabled(true, for: .appleMusic)
        experiments.setEnabled(true, for: .appleMusic)
        precondition(changes == 1 && gated.catalogSources.first == .appleMusic
                     && gated.nativePlaybackService(for: .appleMusic) != nil
                     && gated.libraryAccountSources == [.appleMusic])
        precondition(!experiments.youtubeMusicEnabled, "Experiments are independent")
        let saved = MusicExperimentStore(defaults: defaults)
        precondition(saved.appleMusicEnabled && saved.access.isEnabled(.appleMusic))
        experiments.setEnabled(true, for: .youtubeMusic)
        experiments.setEnabled(false, for: .appleMusic)
        precondition(gated.libraryAccountSources.isEmpty && !gated.supportsOfficialPlayback(for: .appleMusic))
        precondition(gated.catalogService(for: .qq) != nil && experiments.youtubeMusicEnabled)
        let closed = MusicExperimentStore(defaults: defaults)
        precondition(!closed.appleMusicEnabled && closed.youtubeMusicEnabled,
                     "Both switches preserve their independent values across relaunch")
        print("PASS: Labs default off, persistence, independent switches, immediate catalog/native/account capability gates")
        let future = CatalogSource(rawValue: "future-service")!
        let qq = FixtureSource(.qq), netease = FixtureSource(.netease), extra = FixtureSource(future)
        let registry = MusicSourceRegistry(services: [.netease: netease, future: extra, .qq: qq])
        precondition(registry.catalogSources == [.qq, .netease, future])
        precondition(registry.accountSources.isEmpty, "Capabilities are independent from source identity")
        precondition(registry.officialPlaybackService(for: future) != nil)
        let disabled = MusicSourceRegistry(services: [.qq: qq, .netease: netease], enabledSources: [.netease])
        precondition(disabled.catalogSources == [.netease] && disabled.catalogService(for: .qq) == nil)
        precondition(disabled.officialPlaybackService(for: .qq) == nil)
        let native = MusicSourceRegistry(services: [.appleMusic: FixtureNativeSource()])
        precondition(native.supportsOfficialPlayback(for: .appleMusic))
        precondition(native.nativePlaybackService(for: .appleMusic) != nil)
        precondition(native.officialPlaybackService(for: .appleMusic) == nil, "Native playback must not manufacture a stream URL")
        precondition(native.accountSources.isEmpty, "System authorization must stay out of QR/Keychain account flows")
        let disabledNative = MusicSourceRegistry(services: [.appleMusic: FixtureNativeSource()], enabledSources: [])
        precondition(!disabledNative.supportsOfficialPlayback(for: .appleMusic))
        let calls = await qq.requests
        precondition(calls == 0, "Looking up mappings or disabling a source must not call it")
        let data = try JSONEncoder().encode(CatalogEntityID(source: future, kind: .artist, providerID: "original"))
        let restored = try JSONDecoder().decode(CatalogEntityID.self, from: data)
        precondition(restored.source == future && restored.providerID == "original")
        print("PASS: adapter registration, capability routing, internal priority, disabled sources and unknown-source identity preservation")
    }
}
