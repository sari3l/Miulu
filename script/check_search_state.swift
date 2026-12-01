import Foundation
import SwiftData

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
actor FixturePublicPlaylistSource: MusicPublicPlaylistSourceService {
    private(set) var calls = 0
    func publicPlaylistTracks(id: String) async throws -> [MusicTrackSnapshot] {
        calls += 1
        try await Task.sleep(for: .milliseconds(40))
        return [MusicTrackSnapshot(source: .netease, catalogID: id, playbackID: id, title: "Playlist track", artists: ["Fixture"], album: "Fixture", pictureID: nil, lyricID: nil, duration: 60)]
    }
}
nonisolated struct StubRegistry {
    let playlistSource = FixturePublicPlaylistSource()
    func catalogService(for source: CatalogSource) -> (any Sendable)? { source == .netease ? playlistSource : nil }
}
actor SearchCalls {
    private var counts: [String: Int] = [:]
    private var oldPageGate: CheckedContinuation<Void, Never>?
    func holdOldPage() async { await withCheckedContinuation { oldPageGate = $0 } }
    func isOldPageWaiting() -> Bool { oldPageGate != nil }
    func releaseOldPage() { oldPageGate?.resume(); oldPageGate = nil }
    func record(_ query: String, source: CatalogSource) -> Int {
        let key = "\(query):\(source.rawValue)"
        counts[key, default: 0] += 1
        return counts[key]!
    }
    func count(_ query: String, source: CatalogSource) -> Int { counts["\(query):\(source.rawValue)", default: 0] }
}
nonisolated struct MusicCatalogService: Sendable {
    let calls: SearchCalls
    let availableSources: Set<CatalogSource>
    var registeredSources: Set<CatalogSource> { availableSources }
    let registry = StubRegistry()
    init(calls: SearchCalls, availableSources: Set<CatalogSource> = [.netease, .qq, .joox]) {
        self.calls = calls
        self.availableSources = availableSources
    }
    func search(_ query: String, sources: [CatalogSource], page: Int, limit: Int) async -> [SourceSearchResult] {
        var responses: [SourceSearchResult] = []
        for source in sources {
            let count = await calls.record(query, source: source)
            let tracks = (query == "page-cache-race" || (query == "apple-authorization" && source == .appleMusic && count > 1)) ? [MusicTrackSnapshot(source: source,
                catalogID: "response-\(count)", playbackID: "response-\(count)", title: "response-\(count)",
                artists: ["Fixture"], album: "Fixture", pictureID: nil, lyricID: nil, duration: 60)] : []
            responses.append(SourceSearchResult(source: source, tracks: tracks, errorMessage:
                query == "apple-authorization" && source == .appleMusic && count == 1 ? "authorization required" :
                query == "recovery" && source == .joox && count == 1 ? "internal decode error" : nil))
            if query == "page-cache-race", count == 1 { await calls.holdOldPage() }
        }
        // Intentionally ignore cancellation to exercise stale-response protection.
        try? await Task.sleep(for: .milliseconds(query == "slow" || (query == "progressive" && sources.contains(.qq)) ? 600 : 10))
        return responses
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
        let suite = "miulu-search-probe-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let calls = SearchCalls()
        let catalog = MusicCatalogService(calls: calls)
        let state = SearchState(catalog: catalog, defaults: defaults)
        let playlist = MusicPlaylistSnapshot(source: .netease, externalID: "fixture")
        async let firstPlaylist = state.publicPlaylistTracks(for: playlist, contextID: "accountA:1")
        async let secondPlaylist = state.publicPlaylistTracks(for: playlist, contextID: "accountA:1")
        let (_, cachedPlaylist) = try await (firstPlaylist, secondPlaylist)
        precondition(cachedPlaylist.count == 1)
        _ = try await state.publicPlaylistTracks(for: playlist, contextID: "accountA:1")
        let onePlaylistCall = await catalog.registry.playlistSource.calls
        precondition(onePlaylistCall == 1, "Remote detail reloads and concurrent opens share one provider request")
        _ = try await state.publicPlaylistTracks(for: playlist, contextID: "accountA:2")
        _ = try await state.publicPlaylistTracks(for: playlist, contextID: "accountB:2")
        _ = try await state.publicPlaylistTracks(for: playlist, contextID: "accountB:2", forceRefresh: true)
        _ = try await state.publicPlaylistTracks(for: playlist)
        _ = try await state.publicPlaylistTracks(for: playlist)
        let isolatedPlaylistCalls = await catalog.registry.playlistSource.calls
        precondition(isolatedPlaylistCalls == 6, "Account/session changes and explicit retry reload; unscoped public callers never share credential-sensitive cache")
        precondition(state.activeSources == [.qq, .netease, .joox])
        precondition(state.activeSource == .qq, "Suggestions use the highest-priority enabled source")
        for number in 1...7 { state.submitSearch("query \(number)") }
        precondition(state.activeRecentQueries == ["query 7", "query 6", "query 5", "query 4", "query 3"])
        state.submitSearch("query 5")
        precondition(state.activeRecentQueries == ["query 5", "query 7", "query 6", "query 4", "query 3"])
        state.scope = .library
        state.submitSearch("library-only-query")
        await state.refreshRemoteResults()
        precondition(state.remoteResults.isEmpty && state.request.sources.isEmpty, "Library scope does not issue provider searches")
        let localSearchCalls = await calls.count("library-only-query", source: .qq)
        precondition(localSearchCalls == 0)
        state.text = "local typing"
        precondition(!state.suggestionLoadRequest.isActive, "Library scope does not request provider suggestions")
        state.scope = .channels
        state.submitSearch("query 5")
        let artist = MusicArtistSnapshot(source: .qq, providerID: "jay", name: "周杰倫")
        state.recordRecentResult(.artist(artist))
        precondition(state.recentResult(for: "query 5")?.id == BestSearchResult.artist(artist).id)
        state.enabledSources = [.netease, .qq]
        await state.refreshRemoteResults()
        precondition(state.remoteResults.map(\.source) == [.qq, .netease])
        state.submitSearch("query 5")
        await state.refreshRemoteResults()
        let cachedCalls = await calls.count("query 5", source: .qq)
        precondition(cachedCalls == 1, "Submitting a cached query must not refetch successful sources")
        state.retrySearch()
        await state.refreshRemoteResults()
        let retriedCalls = await calls.count("query 5", source: .qq)
        precondition(retriedCalls == 2, "Explicit retry must refresh cached sources")
        state.submitSearch("progressive")
        let progressive = Task { await state.refreshRemoteResults() }
        try await Task.sleep(for: .milliseconds(150))
        precondition(state.remoteResults.map(\.source) == [.netease] && state.isLoading,
                     "Fast sources must render before slow sources finish")
        await progressive.value
        precondition(state.remoteResults.map(\.source) == [.qq, .netease] && !state.isLoading,
                     "Final source order must not depend on network completion order")
        state.enabledSources = [.qq]
        await state.refreshRemoteResults()
        precondition(state.remoteResults.map(\.source) == [.qq])
        let switchedCalls = await calls.count("progressive", source: .qq)
        precondition(switchedCalls == 1, "Changing sources must reuse that source's successful page")
        let isolatedRoute = CatalogQueryRoute(query: "isolated-cache", source: .qq)
        _ = await state.page(for: isolatedRoute, number: 1, limit: 30)
        _ = await state.page(for: isolatedRoute, number: 1, limit: 30)
        let cachedPageCalls = await calls.count("isolated-cache", source: .qq)
        precondition(cachedPageCalls == 1, "A collection reuses successful page content")
        _ = await state.page(for: isolatedRoute, number: 1, limit: 30, forceRefresh: true)
        let refreshedPageCalls = await calls.count("isolated-cache", source: .qq)
        precondition(refreshedPageCalls == 2, "An explicit collection retry bypasses the successful page cache")
        let racedRoute = CatalogQueryRoute(query: "page-cache-race", source: .qq)
        let oldPage = Task { await state.page(for: racedRoute, number: 3, limit: 30) }
        while !(await calls.isOldPageWaiting()) { await Task.yield() }
        let newerPage = await state.page(for: racedRoute, number: 3, limit: 30, forceRefresh: true)
        await calls.releaseOldPage()
        _ = await oldPage.value
        let retainedPage = await state.page(for: racedRoute, number: 3, limit: 30)
        precondition(newerPage?.tracks.first?.title == "response-2" && retainedPage?.tracks.first?.title == "response-2",
                     "A late page request must not overwrite a newer force-refresh cache entry")
        state.enabledSources = [.netease, .joox]
        state.submitSearch("recovery")
        await state.refreshRemoteResults()
        precondition(state.remoteResults.last?.errorMessage != nil)
        state.submitSearch("recovery")
        await state.refreshRemoteResults()
        let failedSourceCalls = await calls.count("recovery", source: .joox)
        let healthySourceCalls = await calls.count("recovery", source: .netease)
        precondition(failedSourceCalls == 2 && healthySourceCalls == 1,
                     "Failures must retry without refetching healthy sources or poisoning the cache")
        precondition(state.remoteResults.allSatisfy { $0.errorMessage == nil })
        state.enabledSources = []
        await state.refreshRemoteResults()
        precondition(state.remoteResults.isEmpty && !state.isLoading)
        let reloaded = SearchState(catalog: catalog, defaults: defaults)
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
        let migrated = SearchState(catalog: catalog, defaults: defaults)
        precondition(migrated.activeRecentQueries == ["a", "b", "c", "d", "e"])
        precondition(migrated.recentQueries.keys.sorted() == ["all"])
        checkSourceDefaults()
        try await checkExperiments()
        try checkPresentation()
        try await checkPublishedMetadata()
        try checkSourcePriority()
        await checkAppleAuthorizationRecovery()
        print("PASS: remote playlist shared cache/context isolation/retry, immediate progressive results, per-source cache reuse/retry/recovery, history, toggles, stale responses, display errors, background metadata mappings")
    }

    @MainActor static func checkExperiments() async throws {
        let suite = "miulu-search-experiments-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["qq"], forKey: "search.enabledSources")
        let experiments = MusicExperimentStore(defaults: defaults)
        let calls = SearchCalls()
        let catalog = MusicCatalogService(calls: calls, availableSources: [.appleMusic, .qq])
        let state = SearchState(catalog: catalog, defaults: defaults, experiments: experiments)
        experiments.onChange = { _ in state.sourceAvailabilityDidChange() }
        precondition(state.availableSources == [.qq] && state.activeSources == [.qq])
        precondition(state.enabledSources == [.appleMusic, .qq], "Hidden experiments preserve search preferences")
        experiments.setEnabled(true, for: .appleMusic)
        precondition(state.activeSources == [.appleMusic, .qq], "Apple search defaults on when Labs is enabled")
        state.enabledSources = [.appleMusic]
        state.submitSearch("slow")
        let track = MusicTrackSnapshot(source: .appleMusic, catalogID: "apple-history", playbackID: "apple-history",
            title: "Apple history", artists: ["Fixture"], album: "Fixture", pictureID: nil, lyricID: nil, duration: 60)
        state.recordRecentResult(.track(track))
        let pending = Task { await state.refreshRemoteResults() }
        try await Task.sleep(for: .milliseconds(50))
        experiments.setEnabled(false, for: .appleMusic)
        await pending.value
        precondition(state.remoteResults.isEmpty && state.activeSources.isEmpty && state.recentResult(for: "slow") == nil,
                     "Closing Labs prevents a late Apple result and hides its recent-result card")
        precondition(state.activeRecentQueries == ["slow"], "History survives disabling an experiment")
        let page = await state.page(for: CatalogQueryRoute(query: "blocked", source: .appleMusic), number: 1, limit: 20)
        let blockedCalls = await calls.count("blocked", source: .appleMusic)
        precondition(page == nil && blockedCalls == 0, "Closed Apple pages never fetch")
        experiments.setEnabled(true, for: .appleMusic)
        precondition(state.recentResult(for: "slow") != nil && state.activeSources == [.appleMusic])
        state.enabledSources = [.qq]
        experiments.setEnabled(false, for: .appleMusic)
        let restored = SearchState(catalog: catalog, defaults: defaults, experiments: experiments)
        experiments.setEnabled(true, for: .appleMusic)
        precondition(restored.activeSources == [.qq], "An explicit search disable survives a Labs off/on and relaunch")
        print("PASS: Labs gates search, pending results, history and pages without losing source choices")
    }

    @MainActor static func checkSourceDefaults() {
        let suite = "miulu-search-source-defaults-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = MusicCatalogService(calls: SearchCalls(), availableSources: [.appleMusic, .qq, .netease, .joox])
        let fresh = SearchState(catalog: catalog, defaults: defaults)
        precondition(fresh.enabledSources == catalog.availableSources, "New installs enable Apple Music with the other sources")
        precondition(fresh.activeSource == .appleMusic, "Apple Music retains its search priority")
        precondition(fresh.browseSource == .appleMusic, "Available Apple Music categories take priority")
        fresh.enabledSources = [.appleMusic]
        precondition(fresh.activeSources == [.appleMusic] && fresh.browseSource == .appleMusic,
                     "Search-source toggles must not redirect category browsing to an unsupported provider")
        fresh.enabledSources = catalog.availableSources
        fresh.enabledSources.remove(.appleMusic)
        precondition(!SearchState(catalog: catalog, defaults: defaults).enabledSources.contains(.appleMusic),
                     "An explicit Apple Music disable survives relaunch")

        defaults.removePersistentDomain(forName: suite)
        defaults.set(["qq"], forKey: "search.enabledSources")
        let migrated = SearchState(catalog: catalog, defaults: defaults)
        precondition(migrated.enabledSources == [.qq, .appleMusic],
                     "Legacy selections gain Apple Music while preserving other disabled sources")
        precondition(migrated.browseSource == .appleMusic, "Migration preserves the available Apple Music category source")
        migrated.enabledSources.remove(.appleMusic)
        precondition(SearchState(catalog: catalog, defaults: defaults).enabledSources == [.qq],
                     "Migration runs only once and preserves later manual choices")

        defaults.removePersistentDomain(forName: suite)
        defaults.set(["qq"], forKey: "search.enabledSources")
        _ = SearchState(catalog: MusicCatalogService(calls: SearchCalls()), defaults: defaults)
        precondition(SearchState(catalog: catalog, defaults: defaults).enabledSources == [.qq, .appleMusic],
                     "An unavailable Apple Music service must not consume its default migration")
        print("PASS: Category priority follows availability; Apple Music search is preselected only behind its opt-in Labs gate, and explicit source choices survive relaunch")
    }

    @MainActor static func checkPublishedMetadata() async throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let track = MusicTrackSnapshot(source: .qq, catalogID: "published-song", playbackID: "published-play",
            title: "Published title", artists: ["Published artist"], album: "Published album",
            pictureID: nil, lyricID: nil, duration: 120)
        let record = LocalTrackRecord(matchKey: "published-song")
        record.title = track.title; record.artistNames = track.artists; record.albumName = track.album
        record.providerReferencesData = try JSONEncoder().encode(track.providerReferences)
        let playlist = Playlist(source: .mock, providerID: "published-list", name: "Published playlist")
        let entry = PlaylistEntry(position: 0, playlist: playlist)
        entry.record = record
        context.insert(record); context.insert(playlist); context.insert(entry)
        try context.save()
        try await LibraryReadStore.reload(in: context)
        let published = LibraryReadStore.shared(in: context).snapshot
        precondition(published.tracksByID[record.localID]?.title == track.title)
        let presentation = CatalogLibraryMetadataPresentation()
        await presentation.load(in: context)
        precondition(presentation.value.identities[track.id] == record.localID.uuidString)
        precondition(presentation.value.contains(result: track, playlistID: playlist.localID, ownership: .local))
        precondition(presentation.value.playlists.first?.tracks.first?.artist == "Published artist")
        print("PASS: committed canonical data publishes through the real ReadStore into search metadata and playlist text")
    }

    @MainActor static func checkAppleAuthorizationRecovery() async {
        let suite = "miulu-search-auth-recovery-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let calls = SearchCalls()
        let state = SearchState(catalog: MusicCatalogService(calls: calls, availableSources: [.appleMusic, .qq, .netease]), defaults: defaults)
        state.submitSearch("apple-authorization")
        await state.refreshRemoteResults()
        precondition(state.remoteResults.first?.source == .appleMusic && state.remoteResults.first?.errorMessage != nil)
        // This is the same invalidation used after the system permission changes.
        state.sourceAvailabilityDidChange()
        await state.refreshRemoteResults()
        precondition(state.remoteResults.first?.source == .appleMusic && state.remoteResults.first?.tracks.count == 1)
        let appleCalls = await calls.count("apple-authorization", source: .appleMusic)
        let qqCalls = await calls.count("apple-authorization", source: .qq)
        precondition(appleCalls == 2 && qqCalls == 1, "Permission recovery retries Apple Music and reuses successful QQ results")
        print("PASS: granting Apple Music access retries its failed source and retains other successful sources")
    }

    static func checkSourcePriority() throws {
        func track(_ source: CatalogSource, _ id: String, artist: String) -> MusicTrackSnapshot {
            MusicTrackSnapshot(source: source, catalogID: id, playbackID: id, title: "夜曲",
                               artists: [artist], album: "Fixture", pictureID: nil, lyricID: nil, duration: 200)
        }
        let apple = [track(.appleMusic, "a1", artist: "Apple First"), track(.appleMusic, "a2", artist: "Apple Second")]
        let qq = track(.qq, "q1", artist: "QQ")
        let netease = track(.netease, "n1", artist: "Netease")
        let pages = [SourceSearchResult(source: .netease, tracks: [netease], errorMessage: nil),
                     SourceSearchResult(source: .qq, tracks: [qq], errorMessage: nil),
                     SourceSearchResult(source: .appleMusic, tracks: apple, errorMessage: nil)]
        for order in [[0,1,2],[0,2,1],[1,0,2],[1,2,0],[2,0,1],[2,1,0]] {
            let value = SearchResultsPresentation.make(query: "夜曲", source: .appleMusic, pages: order.map { pages[$0] }, identities: [:])
            precondition(value.result?.tracks.map(\.id) == (apple + [qq, netease]).map(\.id), "Display priority must not depend on provider completion order or interleaving")
            let bestTracks = value.bestResults.compactMap { item -> MusicTrackSnapshot? in
                if case .track(let track) = item { return track }; return nil
            }
            precondition(bestTracks.map(\.id) == (apple + [qq, netease]).map(\.id), "Equally relevant best results prefer Apple Music, then QQ, then Netease")
        }
        let duplicates = [CatalogSource.netease, .qq, .appleMusic].map { source in
            SourceSearchResult(source: source, tracks: [track(source, source.rawValue, artist: "周杰伦")], errorMessage: nil)
        }
        let merged = SearchResultsPresentation.make(query: "夜曲", source: .appleMusic, pages: duplicates, identities: [:]).result!
        precondition(merged.tracks.count == 1 && merged.tracks[0].source == .appleMusic)
        precondition(Set(merged.tracks[0].providerReferences.map { $0.id.source }) == [.appleMusic, .qq, .netease], "Merging preserves alternate playback endpoints")
        let unrelated = MusicTrackSnapshot(source: .appleMusic, catalogID: "unrelated", playbackID: "unrelated", title: "Another Song",
                                           artists: ["Fixture"], album: "Fixture", pictureID: nil, lyricID: nil, duration: 200)
        let relevant = SearchResultsPresentation.make(query: "夜曲", source: .appleMusic,
            pages: [.init(source: .appleMusic, tracks: [unrelated], errorMessage: nil), pages[1]], identities: [:])
        precondition(relevant.bestResults.first?.id == BestSearchResult.track(qq).id, "Source weight must not outrank a better query match")
        print("PASS: source display order, best-result ties, network-order independence and deduplication prefer Apple Music > QQ > Netease")
    }

    static func checkPresentation() throws {
        let failed = SourceSearchResult(source: .joox, tracks: [], errorMessage: "Joox: internal decoder failure")
        let empty = SourceSearchResult(source: .qq, tracks: [], errorMessage: nil)
        let track = MusicTrackSnapshot(source: .qq, catalogID: "song", playbackID: "song", title: "夜曲",
                                      artists: ["周杰伦"], album: "十一月的萧邦", pictureID: nil, lyricID: nil, duration: 200)
        let success = SourceSearchResult(source: .qq, tracks: [track], errorMessage: nil)
        let usable = SearchResultsPresentation.make(query: "夜曲", source: .qq, pages: [success, failed], identities: [:])
        precondition(usable.result?.tracks.count == 1 && usable.result?.errorMessage == nil)
        precondition(usable.bestResults.first?.id == BestSearchResult.track(track).id)
        let noMatches = SearchResultsPresentation.make(query: "none", source: .qq, pages: [empty, failed], identities: [:])
        precondition(noMatches.result?.errorMessage == nil, "A successful empty source must remain a no-results state")
        let outage = SearchResultsPresentation.make(query: "none", source: .qq, pages: [failed], identities: [:])
        precondition(outage.result?.errorMessage == "暂时无法完成搜索，请稍后重试。")
        let ref = track.providerReferences[0]
        let mapping = CatalogLibraryMetadataSnapshot(rows: [
            .init(localID: "local-song", references: try JSONEncoder().encode([ref]), isTrack: true, isFavorite: true, variantKeys: ["netease:track:alias"]),
            .init(localID: "broken", references: Data("bad json".utf8), isTrack: false, isFavorite: false, variantKeys: ["qq:artist:legacy"])
        ]).resolve()
        precondition(mapping.identities[track.id] == "local-song" && mapping.favorites.contains("netease:track:alias"))
        precondition(mapping.identities["qq:artist:legacy"] == "broken", "Malformed cached references must preserve legacy variants")
    }
}
