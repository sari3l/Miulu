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
    var text = ""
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

    init(catalog: MusicCatalogService) {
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
