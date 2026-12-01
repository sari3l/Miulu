import Foundation

/// Immutable display work performed once per response, outside SwiftUI's body.
nonisolated struct SearchResultsPresentation: Sendable {
    let result: SourceSearchResult?
    let bestResults: [BestSearchResult]

    static func make(query: String, source: CatalogSource, pages: [SourceSearchResult], identities: [String: String]) -> Self {
        guard !pages.isEmpty else { return Self(result: nil, bestResults: []) }
        // Network completion and provider pagination must not change the source
        // preference. Merge recordings first, then order their winning endpoints.
        let orderedPages = CatalogSourcePriority.ordered(pages, by: \.source)
        let tracks = CatalogSourcePriority.ordered(
            UnifiedCatalogIdentity.tracks(orderedPages.flatMap(\.tracks), knownIdentities: identities), by: \.source)
        let artists = CatalogSourcePriority.ordered(UnifiedCatalogIdentity.artists(
            orderedPages.flatMap(\.artists) + tracks.flatMap(\.artistSnapshots),
            recordings: tracks, knownIdentities: identities
        ), by: \.source)
        let albums = CatalogSourcePriority.ordered(UnifiedCatalogIdentity.albums(
            orderedPages.flatMap(\.albums) + tracks.compactMap(\.albumSnapshot), knownIdentities: identities
        ), by: \.source)
        // A failed optional source must not turn usable results (or a successful
        // empty response) into an error. Raw provider errors stay in diagnostics.
        let failed = tracks.isEmpty && artists.isEmpty && albums.isEmpty
            && pages.allSatisfy { $0.errorMessage != nil }
        let result = SourceSearchResult(
            source: source, tracks: tracks, artists: artists, albums: albums,
            errorMessage: failed ? "暂时无法完成搜索，请稍后重试。" : nil
        )
        let ranked = rankedResults(tracks.map(BestSearchResult.track), query: query, limit: 4, category: 0)
            + rankedResults(albums.map(BestSearchResult.album), query: query, limit: 2, category: 1)
            + rankedResults(artists.map(BestSearchResult.artist), query: query, limit: 2, category: 2)
        let best = ranked.sorted { lhs, rhs in
            if lhs.matchesQuery != rhs.matchesQuery { return lhs.matchesQuery }
            if lhs.order != rhs.order { return lhs.order < rhs.order }
            return lhs.category < rhs.category
        }.map(\.item)
        return Self(result: result, bestResults: best)
    }

    private struct RankedResult {
        let item: BestSearchResult
        let order: SearchResultOrderingKey
        let category: Int
        let matchesQuery: Bool
    }

    private static func rankedResults(_ candidates: [BestSearchResult], query: String, limit: Int, category: Int) -> [RankedResult] {
        candidates.enumerated().map {
            let relevance = $0.element.relevance(to: query)
            return RankedResult(item: $0.element, order: relevance.orderingKey(providerRank: $0.offset),
                                category: category, matchesQuery: relevance.providerRankBoost > 0)
        }.sorted {
            if $0.matchesQuery != $1.matchesQuery { return $0.matchesQuery }
            return $0.order < $1.order
        }.prefix(limit).map { $0 }
    }

}
