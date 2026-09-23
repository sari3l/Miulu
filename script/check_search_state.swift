import Foundation

// The real SearchState runs against a deterministic catalog, without credentials/network.
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}
nonisolated enum MusicServiceError: Error { case sourceUnavailable, invalidResponse }
nonisolated struct MusicPlaylistSnapshot { let source: CatalogSource; let externalID: String }
nonisolated protocol MusicPublicPlaylistSourceService: Sendable {
    func publicPlaylistTracks(id: String) async throws -> [MusicTrackSnapshot]
}
nonisolated struct MusicSearchSuggestion: Hashable, Sendable {
    static func limited(_ values: [Self], to: Int) -> [Self] { Array(values.prefix(to)) }
}
nonisolated struct MusicCatalogPage<Item: Sendable>: Sendable { let items: [Item] }
nonisolated struct MusicArtistContent: Sendable {}
nonisolated struct StubRegistry {
    func catalogService(for source: CatalogSource) -> (any Sendable)? { nil }
}
nonisolated struct MusicCatalogService: Sendable {
    let availableSources: Set<CatalogSource> = [.netease, .qq, .joox]
    let registry = StubRegistry()
    func search(_ query: String, sources: [CatalogSource], page: Int, limit: Int) async -> [SourceSearchResult] {
        // Intentionally ignore cancellation to exercise stale-response protection.
        try? await Task.sleep(for: .milliseconds(query == "slow" || (query == "progressive" && sources.contains(.qq)) ? 600 : 10))
        return sources.map { SourceSearchResult(source: $0, tracks: [], errorMessage: nil) }
    }
    func searchSuggestions(_ query: String, source: CatalogSource, limit: Int) async throws -> [MusicSearchSuggestion] { [] }
    func albumTracks(for album: MusicAlbumSnapshot, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot> { .init(items: []) }
    func artistTrackSources(for artist: MusicArtistSnapshot) -> [CatalogEntityID] { [] }
    func artistHeroArtwork(for artist: MusicArtistSnapshot, recordings: [MusicTrackSnapshot]) async -> String? { nil }
    func artistTracks(for artist: CatalogEntityID, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot> { .init(items: []) }
    func artistContent(for artist: MusicArtistSnapshot, page: Int, limit: Int) async throws -> MusicArtistContent { .init() }
}

@main struct SearchStateProbe {
    @MainActor static func main() async throws {
        precondition(SearchTextRelevance.evaluate(query: "陈奕迅", primaryFields: [], secondaryFields: ["陳奕迅"])
                     == SearchTextRelevance.evaluate(query: "陈奕迅", primaryFields: [], secondaryFields: ["陈奕迅"]),
                     "Traditional and simplified artist names must have identical search relevance")
        let suite = "elk-search-probe-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = SearchState(catalog: MusicCatalogService(), defaults: defaults)
        precondition(state.activeSources == [.qq, .netease, .joox])
        precondition(state.activeSource == .qq, "Suggestions use the highest-priority enabled source")
        for number in 1...7 { state.submitSearch("query \(number)") }
        precondition(state.activeRecentQueries == ["query 7", "query 6", "query 5", "query 4", "query 3"])
        state.submitSearch("query 5")
        precondition(state.activeRecentQueries == ["query 5", "query 7", "query 6", "query 4", "query 3"])
        let artist = MusicArtistSnapshot(source: .qq, providerID: "jay", name: "周杰倫")
        state.recordRecentResult(.artist(artist))
        precondition(state.recentResult(for: "query 5")?.id == BestSearchResult.artist(artist).id)
        state.enabledSources = [.netease, .qq]
        await state.refreshRemoteResults()
        precondition(state.remoteResults.map(\.source) == [.qq, .netease])
        state.submitSearch("progressive")
        let progressive = Task { await state.refreshRemoteResults() }
        try await Task.sleep(for: .milliseconds(450))
        precondition(state.remoteResults.map(\.source) == [.netease] && state.isLoading,
                     "Fast sources must render before slow sources finish")
        await progressive.value
        precondition(state.remoteResults.map(\.source) == [.qq, .netease] && !state.isLoading,
                     "Final source order must not depend on network completion order")
        state.enabledSources = [.qq]
        await state.refreshRemoteResults()
        precondition(state.remoteResults.map(\.source) == [.qq])
        state.enabledSources = []
        await state.refreshRemoteResults()
        precondition(state.remoteResults.isEmpty && !state.isLoading)
        let reloaded = SearchState(catalog: MusicCatalogService(), defaults: defaults)
        precondition(reloaded.enabledSources.isEmpty)
        precondition(reloaded.activeRecentQueries == state.activeRecentQueries)
        precondition(reloaded.recentResult(for: "query 5")?.id == BestSearchResult.artist(artist).id)
        state.enabledSources = [.netease]
        state.submitSearch("slow")
        let old = Task { await state.refreshRemoteResults() }
        try await Task.sleep(for: .milliseconds(400))
        state.enabledSources = [.qq]
        state.submitSearch("fast")
        await state.refreshRemoteResults()
        await old.value
        precondition(state.remoteResults.map(\.source) == [.qq], "Late requests must not replace the current source selection")
        state.clearRecentSearches()
        precondition(state.activeRecentQueries.isEmpty && state.recentResult(for: "query 5") == nil)
        defaults.set(["netease": ["a", "b", "c", "d", "e", "f"]], forKey: "search.recentQueries")
        let migrated = SearchState(catalog: MusicCatalogService(), defaults: defaults)
        precondition(migrated.activeRecentQueries == ["a", "b", "c", "d", "e"])
        precondition(migrated.recentQueries.keys.sorted() == ["all"])
        print("PASS: progressive results, history migration, five-entry history, deduplication, card persistence, multi-source requests, all-off state, saved toggles and stale-response protection")
    }
}
