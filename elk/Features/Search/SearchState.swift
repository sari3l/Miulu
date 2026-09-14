import Foundation
import Observation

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
        guard let activeSource else { return nil }
        return recentResultCards[activeSource.rawValue]?[query]
    }

    func recordRecentResult(_ item: BestSearchResult) {
        guard !submittedQuery.isEmpty, let activeSource else { return }
        let source: CatalogSource
        switch item {
        case .artist(let artist): source = artist.source
        case .album(let album): source = album.source
        case .track(let track): source = track.source
        }
        guard source == activeSource else { return }
        recentResultCards[source.rawValue, default: [:]][submittedQuery] = item
        let retained = Set(activeRecentQueries)
        recentResultCards[source.rawValue] = recentResultCards[source.rawValue]?.filter { retained.contains($0.key) }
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
        guard let activeSource else { return [] }
        return recentQueries[activeSource.rawValue] ?? []
    }

    func publicPlaylistTracks(for playlist: MusicPlaylistSnapshot) async throws -> [MusicTrackSnapshot] {
        guard let service = catalog.registry.catalogService(for: playlist.source) as? any MusicPublicPlaylistSourceService else {
            throw MusicServiceError.sourceUnavailable
        }
        let tracks = try await service.publicPlaylistTracks(id: playlist.externalID)
        try Task.checkCancellation()
        guard tracks.allSatisfy({ $0.source == playlist.source }) else { throw MusicServiceError.invalidResponse }
        return tracks
    }

    func clearRecentSearches() {
        guard let activeSource else { return }
        recentQueries[activeSource.rawValue] = []
        recentResultCards[activeSource.rawValue] = [:]
        persistRecentResultCards()
        defaults.set(recentQueries, forKey: "search.recentQueries")
    }
    private(set) var submittedQuery = ""
    var selectedSource: CatalogSource?
    private(set) var suggestions: [MusicSearchSuggestion] = []
    private(set) var isLoadingSuggestions = false
    private(set) var suggestionErrorMessage: String?
    private(set) var remoteResults: [SourceSearchResult] = []
    private(set) var isLoading = false
    private(set) var refreshRevision = 0

    @ObservationIgnored private let catalog: MusicCatalogService
    @ObservationIgnored private let searchableSources: Set<CatalogSource>
    @ObservationIgnored private var lastLoadedRequest: SearchRequest?
    @ObservationIgnored private var loadingRequest: SearchRequest?
    @ObservationIgnored private var loadingID: UUID?
    @ObservationIgnored private var forcedReloadRequests: Set<SearchRequest> = []
    @ObservationIgnored private var remoteResultCache: [
        SearchRequest: [SourceSearchResult]
    ] = [:]
    @ObservationIgnored private var catalogPageCache: [
        CatalogPageRequest: SourceSearchResult
    ] = [:]
    @ObservationIgnored private var suggestionCache: [
        SearchSuggestionLoadRequest: [MusicSearchSuggestion]
    ] = [:]
    @ObservationIgnored private var loadingSuggestionRequest: SearchSuggestionLoadRequest?
    @ObservationIgnored private var loadingSuggestionID: UUID?

    init(catalog: MusicCatalogService, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.recentResultCards = defaults.data(forKey: "search.recentResultCards")
            .flatMap { try? JSONDecoder().decode([String: [String: BestSearchResult]].self, from: $0) } ?? [:]
        self.recentQueries = defaults.dictionary(forKey: "search.recentQueries") as? [String: [String]] ?? [:]
        self.catalog = catalog
        self.searchableSources = catalog.availableSources
        self.selectedSource = Self.orderedRemoteSources(catalog.availableSources).first
    }

    var activeSource: CatalogSource? {
        guard let selectedSource, searchableSources.contains(selectedSource) else { return nil }
        return selectedSource
    }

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
            source: activeSource
        )
    }

    var loadRequest: SearchLoadRequest {
        SearchLoadRequest(request: request, revision: refreshRevision)
    }

    var suggestionLoadRequest: SearchSuggestionLoadRequest {
        SearchSuggestionLoadRequest(
            query: inputQuery,
            source: activeSource,
            isActive: hasPendingQuery
        )
    }

    func submitSearch(_ query: String? = nil) {
        let normalizedQuery = Self.normalized(query ?? text)
        text = normalizedQuery
        if !normalizedQuery.isEmpty, let activeSource {
            var entries = activeRecentQueries.filter { $0.localizedCaseInsensitiveCompare(normalizedQuery) != .orderedSame }
            entries.insert(normalizedQuery, at: 0)
            recentQueries[activeSource.rawValue] = Array(entries.prefix(20))
            defaults.set(recentQueries, forKey: "search.recentQueries")
        }

        let isSameQuery = normalizedQuery == submittedQuery
        if isSameQuery {
            let requested = SearchRequest(
                query: normalizedQuery,
                source: activeSource
            )
            if !normalizedQuery.isEmpty, requested.source != nil {
                forcedReloadRequests.insert(requested)
            }
        } else {
            submittedQuery = normalizedQuery
        }

        clearSearchSuggestions()
        if normalizedQuery.isEmpty {
            clearRemoteResults()
        }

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
        guard !requested.query.isEmpty, let source = requested.source else {
            clearRemoteResults()
            return
        }
        let forceReload = forcedReloadRequests.remove(requested) != nil
        if !forceReload, let cached = remoteResultCache[requested] {
            remoteResults = cached
            isLoading = false
            lastLoadedRequest = requested
            return
        }
        guard forceReload || requested != lastLoadedRequest else { return }

        let loadID = UUID()
        lastLoadedRequest = nil
        loadingRequest = requested
        loadingID = loadID
        isLoading = true
        remoteResults = []
        do {
            try await Task.sleep(for: .milliseconds(350))
        } catch {
            finishLoading(requested, id: loadID)
            return
        }
        guard !Task.isCancelled,
              request == requested,
              loadingRequest == requested,
              loadingID == loadID else {
            finishLoading(requested, id: loadID)
            return
        }
        let results = await catalog.search(
            requested.query,
            sources: [source],
            page: 1,
            limit: source == .joox ? 20 : 24
        )
        guard !Task.isCancelled,
              request == requested,
              loadingRequest == requested,
              loadingID == loadID else {
            finishLoading(requested, id: loadID)
            return
        }
        remoteResults = results
        remoteResultCache[requested] = results
        lastLoadedRequest = requested
        loadingRequest = nil
        loadingID = nil
        isLoading = false
    }

    /// Fetches an isolated page for a pushed search collection without
    /// mutating the committed results shown by `SearchView`.
    func page(
        for route: CatalogQueryRoute,
        number: Int,
        limit: Int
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
        if let cached = catalogPageCache[pageRequest] {
            return cached
        }

        let results = await catalog.search(
            route.query,
            sources: [route.source],
            page: number,
            limit: limit
        )
        guard !Task.isCancelled else { return nil }
        let result = results.first { $0.source == route.source }
        if let result, result.errorMessage == nil {
            catalogPageCache[pageRequest] = result
        }
        return result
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

    func clearRemoteResults() {
        remoteResults = []
        isLoading = false
        lastLoadedRequest = nil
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
        CatalogSource.remoteSources.filter(sources.contains)
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
