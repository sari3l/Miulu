import Foundation
import Observation

enum MusicSearchScope: String, CaseIterable, Identifiable {
    case channels = "渠道"
    case library = "资料库"
    var id: Self { self }
}

private struct CatalogPageRequest: Hashable, Sendable {
    let route: CatalogQueryRoute
    let number: Int
    let limit: Int
}

nonisolated struct SearchSuggestionLoadRequest: Hashable, Sendable {
    let query: String
    let source: CatalogSource?
    let isActive: Bool
}

@Observable
@MainActor
final class SearchState {
    var scope = MusicSearchScope.channels
    var text = "" {
        didSet {
            if Self.normalized(text).isEmpty, !submittedQuery.isEmpty {
                submittedQuery = ""
                clearRemoteResults()
            }
        }
    }
    private(set) var recentResultCards: [String: [String: BestSearchResult]]

    func recentResult(for query: String) -> BestSearchResult? {
        guard let item = recentResultCards["all"]?[query] else { return nil }
        let source: CatalogSource
        switch item {
        case .artist(let artist): source = artist.source
        case .album(let album): source = album.source
        case .track(let track): source = track.source
        }
        guard searchableSources.contains(source) else { return nil }
        return item
    }

    func sourceAvailabilityDidChange() {
        // Permission/storefront changes must not reuse an old Apple Music page.
        // Keep healthy responses from the other providers for the retry.
        catalogPageCache.remove { $0.route.source == .appleMusic }
        suggestionCache.remove { $0.source == .appleMusic }
        pageCacheLoadIDs = pageCacheLoadIDs.filter { $0.key.route.source != .appleMusic }
        clearRemoteResults()
        suggestions = []
        refreshRevision += 1
    }

    func recordRecentResult(_ item: BestSearchResult) {
        guard !submittedQuery.isEmpty else { return }
        let source: CatalogSource
        switch item {
        case .artist(let artist): source = artist.source
        case .album(let album): source = album.source
        case .track(let track): source = track.source
        }
        guard enabledSources.contains(source) else { return }
        recentResultCards["all", default: [:]][submittedQuery] = item
        let retained = Set(activeRecentQueries)
        recentResultCards["all"] = recentResultCards["all"]?.filter { retained.contains($0.key) }
        persistRecentResultCards()
    }

    private func persistRecentResultCards() {
        if let data = try? JSONEncoder().encode(recentResultCards) {
            defaults.set(data, forKey: "search.recentResultCards")
        }
    }

    private(set) var recentQueries: [String: [String]]
    @ObservationIgnored private let defaults: UserDefaults

    var activeRecentQueries: [String] {
        Array((recentQueries["all"] ?? []).prefix(5))
    }

    func publicPlaylistTracks(for playlist: MusicPlaylistSnapshot, contextID: String? = nil,
                              forceRefresh: Bool = false) async throws -> [MusicTrackSnapshot] {
        guard let service = catalog.registry.catalogService(for: playlist.source) as? any MusicPublicPlaylistSourceService else {
            throw MusicServiceError.sourceUnavailable
        }
        let source = playlist.source
        let playlistID = playlist.externalID
        // Callers without account context retain uncached semantics. A public
        // endpoint can still vary with the provider's active credentials.
        guard let contextID else {
            return try await CatalogPlaylistSnapshots.validated(source: source) {
                try await service.publicPlaylistTracks(id: playlistID)
            }
        }
        return try await cachedPlaylistTracks(for: playlist, contextID: contextID,
                                               isPublic: true, forceRefresh: forceRefresh) {
            try await service.publicPlaylistTracks(id: playlistID)
        }
    }

    func cachedPlaylistTracks(for playlist: MusicPlaylistSnapshot, contextID: String,
                              isPublic: Bool = false, forceRefresh: Bool = false,
                              load: @escaping @Sendable () async throws -> [MusicTrackSnapshot]) async throws -> [MusicTrackSnapshot] {
        guard searchableSources.contains(playlist.source) else { throw MusicServiceError.sourceUnavailable }
        let key = CatalogPlaylistSnapshots.Key(namespace: playlistCacheNamespace, source: playlist.source,
                                               playlistID: playlist.externalID, contextID: contextID, isPublic: isPublic)
        let tracks = try await CatalogPlaylistSnapshots.value(for: key, forceRefresh: forceRefresh, load: load)
        guard searchableSources.contains(playlist.source) else { throw CancellationError() }
        return tracks
    }

    func clearRecentSearches() {
        recentQueries = [:]
        recentResultCards = [:]
        persistRecentResultCards()
        defaults.set(recentQueries, forKey: "search.recentQueries")
    }
    private(set) var submittedQuery = ""
    var enabledSources: Set<CatalogSource> {
        didSet {
            defaults.set(enabledSources.map(\.rawValue).sorted(), forKey: "search.enabledSources")
        }
    }
    private(set) var suggestions: [MusicSearchSuggestion] = []
    private(set) var isLoadingSuggestions = false
    private(set) var suggestionErrorMessage: String?
    private(set) var remoteResults: [SourceSearchResult] = []
    private(set) var isLoading = false
    private(set) var refreshRevision = 0

    @ObservationIgnored private let playlistCacheNamespace = UUID()
    @ObservationIgnored private let catalog: MusicCatalogService
    @ObservationIgnored private let experiments: MusicExperimentStore?
    private var searchableSources: Set<CatalogSource> {
        var sources = catalog.availableSources
        if experiments?.appleMusicEnabled == false { sources.remove(.appleMusic) }
        return sources
    }
    @ObservationIgnored private var loadingRequest: SearchRequest?
    @ObservationIgnored private var loadingID: UUID?
    @ObservationIgnored private var forcedReloadRequests: Set<SearchRequest> = []
    @ObservationIgnored private var catalogPageCache = SearchPageCache<CatalogPageRequest, SourceSearchResult>(limit: 48)
    @ObservationIgnored private var pageCacheLoadIDs: [CatalogPageRequest: UUID] = [:]
    @ObservationIgnored private var suggestionCache = SearchPageCache<SearchSuggestionLoadRequest, [MusicSearchSuggestion]>(limit: 24)
    @ObservationIgnored private var loadingSuggestionRequest: SearchSuggestionLoadRequest?
    @ObservationIgnored private var loadingSuggestionID: UUID?

    init(catalog: MusicCatalogService, defaults: UserDefaults = .standard,
         experiments: MusicExperimentStore? = nil) {
        self.defaults = defaults
        self.recentResultCards = defaults.data(forKey: "search.recentResultCards")
            .flatMap { try? JSONDecoder().decode([String: [String: BestSearchResult]].self, from: $0) } ?? [:]
        self.recentQueries = defaults.dictionary(forKey: "search.recentQueries") as? [String: [String]] ?? [:]
        self.catalog = catalog
        self.experiments = experiments
        let savedSources = defaults.stringArray(forKey: "search.enabledSources")
        var selection = savedSources.map { Set($0.compactMap(CatalogSource.init(rawValue:))).intersection(catalog.registeredSources) }
            ?? catalog.registeredSources
        // Older selections predate Apple Music. Enable it once, then respect later toggles.
        if catalog.registeredSources.contains(.appleMusic),
           !defaults.bool(forKey: "search.appleMusicDefaultApplied") {
            selection.insert(.appleMusic)
            defaults.set(true, forKey: "search.appleMusicDefaultApplied")
        }
        self.enabledSources = selection
        defaults.set(selection.map(\.rawValue).sorted(), forKey: "search.enabledSources")
        if recentQueries["all"] == nil {
            var seen = Set<String>()
            recentQueries["all"] = Array(Self.orderedRemoteSources(catalog.availableSources)
                .flatMap { recentQueries[$0.rawValue] ?? [] }.filter { seen.insert($0).inserted }.prefix(5))
            for source in Self.orderedRemoteSources(catalog.availableSources) {
                for query in recentQueries["all"] ?? [] where recentResultCards["all"]?[query] == nil {
                    recentResultCards["all", default: [:]][query] = recentResultCards[source.rawValue]?[query]
                }
            }
        }
        let history = Array((recentQueries["all"] ?? []).prefix(5))
        recentQueries = ["all": history]
        recentResultCards = ["all": (recentResultCards["all"] ?? [:]).filter { history.contains($0.key) }]
        defaults.set(recentQueries, forKey: "search.recentQueries")
        persistRecentResultCards()
    }

    var activeSource: CatalogSource? {
        activeSources.first
    }

    var activeSources: [CatalogSource] { availableSources.filter(enabledSources.contains) }

    // Labs governs Apple Music browsing; the search selection governs queries
    // only. Category loading can fall back if the preferred provider has no data.
    var browseSource: CatalogSource { searchableSources.contains(.appleMusic) ? .appleMusic : .qq }

    var showsSourceSwitcher: Bool {
        availableSources.count > 1
    }

    var availableSources: [CatalogSource] {
        Self.orderedRemoteSources(searchableSources)
    }

    var inputQuery: String {
        Self.normalized(text)
    }

    var hasPendingQuery: Bool {
        inputQuery != submittedQuery
    }

    var request: SearchRequest {
        SearchRequest(
            query: submittedQuery,
            sources: scope == .channels ? activeSources : []
        )
    }

    var loadRequest: SearchLoadRequest {
        SearchLoadRequest(request: request, revision: refreshRevision)
    }

    var suggestionLoadRequest: SearchSuggestionLoadRequest {
        SearchSuggestionLoadRequest(
            query: inputQuery,
            source: activeSource,
            isActive: scope == .channels && hasPendingQuery
        )
    }

    func submitSearch(_ query: String? = nil) {
        let normalizedQuery = Self.normalized(query ?? text)
        text = normalizedQuery
        if !normalizedQuery.isEmpty {
            var entries = activeRecentQueries.filter { $0.localizedCaseInsensitiveCompare(normalizedQuery) != .orderedSame }
            entries.insert(normalizedQuery, at: 0)
            recentQueries["all"] = Array(entries.prefix(5))
            let retained = Set(recentQueries["all"] ?? [])
            recentResultCards["all"] = recentResultCards["all"]?.filter { retained.contains($0.key) }
            persistRecentResultCards()
            defaults.set(recentQueries, forKey: "search.recentQueries")
        }

        submittedQuery = normalizedQuery

        clearSearchSuggestions()
        if normalizedQuery.isEmpty {
            clearRemoteResults()
        }

        refreshRevision &+= 1
    }

    func retrySearch() {
        guard !submittedQuery.isEmpty, !activeSources.isEmpty else { return }
        forcedReloadRequests.insert(request)
        refreshRevision &+= 1
    }

    func refreshSearchSuggestions() async {
        let requested = suggestionLoadRequest
        guard requested.isActive,
              !requested.query.isEmpty,
              let source = requested.source else {
            clearSearchSuggestions()
            return
        }
        if let cached = suggestionCache[requested] {
            suggestions = cached
            isLoadingSuggestions = false
            suggestionErrorMessage = nil
            loadingSuggestionRequest = nil
            loadingSuggestionID = nil
            return
        }

        let loadID = UUID()
        suggestions = []
        suggestionErrorMessage = nil
        isLoadingSuggestions = true
        loadingSuggestionRequest = requested
        loadingSuggestionID = loadID

        do {
            try await Task.sleep(for: .milliseconds(300))
            try Task.checkCancellation()
            guard suggestionLoadRequest == requested,
                  loadingSuggestionRequest == requested,
                  loadingSuggestionID == loadID else {
                finishSuggestionLoading(requested, id: loadID)
                return
            }
            let values = try await catalog.searchSuggestions(
                requested.query,
                source: source,
                limit: 12
            )
            try Task.checkCancellation()
            guard suggestionLoadRequest == requested,
                  loadingSuggestionRequest == requested,
                  loadingSuggestionID == loadID else {
                finishSuggestionLoading(requested, id: loadID)
                return
            }
            let limited = MusicSearchSuggestion.limited(values, to: 12)
            suggestions = limited
            suggestionCache[requested] = limited
            finishSuggestionLoading(requested, id: loadID)
        } catch is CancellationError {
            finishSuggestionLoading(requested, id: loadID)
        } catch {
            guard suggestionLoadRequest == requested,
                  loadingSuggestionRequest == requested,
                  loadingSuggestionID == loadID else {
                finishSuggestionLoading(requested, id: loadID)
                return
            }
            suggestions = []
            suggestionErrorMessage = error.localizedDescription
            finishSuggestionLoading(requested, id: loadID)
        }
    }

    func refreshRemoteResults() async {
        guard !hasPendingQuery else { return }
        let requested = request
        guard !requested.query.isEmpty, !requested.sources.isEmpty else {
            clearRemoteResults()
            return
        }
        let forceReload = forcedReloadRequests.remove(requested) != nil
        let loadID = UUID()
        loadingRequest = requested
        loadingID = loadID
        // Cache successful sources independently. Revisiting a query or changing
        // enabled sources must not refetch sources that already answered it.
        var cached: [CatalogSource: SourceSearchResult] = [:]
        for source in requested.sources {
            let key = CatalogPageRequest(route: CatalogQueryRoute(query: requested.query, source: source), number: 1, limit: 20)
            cached[source] = catalogPageCache[key]
        }
        remoteResults = requested.sources.compactMap { cached[$0] }
        let sourcesToLoad = requested.sources.filter { forceReload || cached[$0] == nil }
        let pageLoadIDs = Dictionary(uniqueKeysWithValues: sourcesToLoad.map { source in
            let key = CatalogPageRequest(route: CatalogQueryRoute(query: requested.query, source: source), number: 1, limit: 20)
            return (source, beginPageLoad(key))
        })
        defer {
            for (source, id) in pageLoadIDs {
                let key = CatalogPageRequest(route: CatalogQueryRoute(query: requested.query, source: source), number: 1, limit: 20)
                finishPageLoad(nil, for: key, id: id)
            }
        }
        isLoading = !sourcesToLoad.isEmpty
        guard !Task.isCancelled,
              request == requested,
              loadingRequest == requested,
              loadingID == loadID else {
            finishLoading(requested, id: loadID)
            return
        }
        let results = await withTaskGroup(of: [SourceSearchResult].self) { group in
            for source in sourcesToLoad {
                group.addTask { [catalog] in
                    await catalog.search(requested.query, sources: [source], page: 1, limit: 20)
                }
            }
            var completed = cached
            for await page in group {
                guard !Task.isCancelled, request == requested, loadingID == loadID else {
                    group.cancelAll()
                    break
                }
                for result in page {
                    if let id = pageLoadIDs[result.source] {
                        let key = CatalogPageRequest(route: CatalogQueryRoute(query: requested.query, source: result.source), number: 1, limit: 20)
                        finishPageLoad(result, for: key, id: id)
                    }
                    if result.errorMessage == nil {
                        completed[result.source] = result
                    } else if completed[result.source] == nil {
                        completed[result.source] = result
                    }
                }
                remoteResults = requested.sources.compactMap { completed[$0] }
            }
            return remoteResults
        }
        guard !Task.isCancelled,
              request == requested,
              loadingRequest == requested,
              loadingID == loadID else {
            finishLoading(requested, id: loadID)
            return
        }
        remoteResults = results
        loadingRequest = nil
        loadingID = nil
        isLoading = false
    }

    /// Fetches an isolated page for a pushed search collection without
    /// mutating the committed results shown by `SearchView`.
    func page(
        for route: CatalogQueryRoute,
        number: Int,
        limit: Int,
        forceRefresh: Bool = false
    ) async -> SourceSearchResult? {
        guard !route.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              number > 0,
              limit > 0,
              searchableSources.contains(route.source)
        else {
            return nil
        }

        let pageRequest = CatalogPageRequest(
            route: route,
            number: number,
            limit: limit
        )
        if !forceRefresh, let cached = catalogPageCache[pageRequest] {
            return cached
        }

        let loadID = beginPageLoad(pageRequest)
        defer { finishPageLoad(nil, for: pageRequest, id: loadID) }
        let results = await catalog.search(
            route.query,
            sources: [route.source],
            page: number,
            limit: limit
        )
        guard !Task.isCancelled, searchableSources.contains(route.source) else { return nil }
        let result = results.first { $0.source == route.source }
        finishPageLoad(result, for: pageRequest, id: loadID)
        return result
    }

    /// A disappearing page may leave a shared request running. Only the newest
    /// fetch for this key can refill the cache after an explicit retry.
    private func beginPageLoad(_ request: CatalogPageRequest) -> UUID {
        let id = UUID()
        pageCacheLoadIDs[request] = id
        return id
    }

    private func finishPageLoad(_ result: SourceSearchResult?, for request: CatalogPageRequest, id: UUID) {
        guard pageCacheLoadIDs[request] == id else { return }
        pageCacheLoadIDs[request] = nil
        if let result, result.errorMessage == nil { catalogPageCache[request] = result }
    }

    /// Loads a provider-native album page without changing the active search.
    func albumTracks(
        for album: MusicAlbumSnapshot,
        page: Int,
        limit: Int
    ) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        guard searchableSources.contains(album.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        return try await catalog.albumTracks(
            for: album,
            page: page,
            limit: limit
        )
    }

    /// Loads provider-native artist tracks and albums without changing search.
    func artistContent(
        for artist: MusicArtistSnapshot,
        page: Int,
        limit: Int
    ) async throws -> MusicArtistContent {
        guard searchableSources.contains(artist.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        return try await catalog.artistContent(
            for: artist,
            page: page,
            limit: limit
        )
    }

    func artistTrackSources(for artist: MusicArtistSnapshot) -> [CatalogEntityID] {
        catalog.artistTrackSources(for: artist)
    }

    func artistHeroArtwork(for artist: MusicArtistSnapshot, recordings: [MusicTrackSnapshot]) async -> String? {
        await catalog.artistHeroArtwork(for: artist, recordings: recordings)
    }

    func artistTracks(for artistID: CatalogEntityID, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        try await catalog.artistTracks(for: artistID, page: page, limit: limit)
    }

    func clearRemoteResults() {
        remoteResults = []
        isLoading = false
        loadingRequest = nil
        loadingID = nil
    }

    private func clearSearchSuggestions() {
        suggestions = []
        isLoadingSuggestions = false
        suggestionErrorMessage = nil
        loadingSuggestionRequest = nil
        loadingSuggestionID = nil
    }

    private func finishSuggestionLoading(
        _ requested: SearchSuggestionLoadRequest,
        id: UUID
    ) {
        guard loadingSuggestionRequest == requested,
              loadingSuggestionID == id else {
            return
        }
        loadingSuggestionRequest = nil
        loadingSuggestionID = nil
        isLoadingSuggestions = false
    }

    private func finishLoading(_ requested: SearchRequest, id: UUID) {
        guard loadingRequest == requested, loadingID == id else { return }
        loadingRequest = nil
        loadingID = nil
        if request == requested { isLoading = false }
    }

    private static func orderedRemoteSources(
        _ sources: Set<CatalogSource>
    ) -> [CatalogSource] {
        CatalogSourcePriority.ordered(sources.sorted { $0.rawValue < $1.rawValue }, by: { $0 })
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Bounded FIFO response pages with a short expiry. This cache never persists.
private struct SearchPageCache<Key: Hashable, Value> {
    let limit: Int
    init(limit: Int) { self.limit = max(1, limit) }
    private var values: [Key: (Value, Date)] = [:]
    private var order: [Key] = []
    mutating func remove(where predicate: (Key) -> Bool) {
        for key in Array(values.keys) where predicate(key) { values[key] = nil }
        order.removeAll(where: predicate)
    }
    subscript(key: Key) -> Value? {
        get {
            guard let (value, expires) = values[key], expires > .now else { return nil }
            return value
        }
        set {
            order.removeAll { $0 == key }
            values[key] = nil
            guard let newValue else { return }
            while order.count >= limit { values[order.removeFirst()] = nil }
            order.append(key)
            values[key] = (newValue, .now.addingTimeInterval(900))
        }
    }
}
