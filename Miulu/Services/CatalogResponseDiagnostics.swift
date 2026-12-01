import Foundation
import OSLog

/// Privacy-safe catalog diagnostics (response summaries are debug-only). This logger never
/// receives raw transport payloads, request headers, cookies, or account IDs.
nonisolated enum CatalogResponseDiagnostics {
    static func searchFailed(source: CatalogSource, page: Int, error: Error) {
        // Keep provider diagnostics out of the user-facing search results.
        // Error text may contain transport details, so keep it private.
        logger.error("search_failed source=\(source.rawValue, privacy: .public) page=\(page, privacy: .public) error=\(error.localizedDescription, privacy: .private)")
    }

    static func mappedSearch(
        source: CatalogSource,
        page: Int,
        tracks: [MusicTrackSnapshot]
    ) {
        #if DEBUG
        let trackCount = tracks.count
        let artists = Set(tracks.flatMap(\.artistSnapshots).map(\.id))
        let albums = Set(tracks.compactMap(\.albumSnapshot?.id))
        let artworkCount = tracks.lazy.filter { $0.pictureID?.isEmpty == false }.count
        let artistIDCount = tracks.lazy.filter { !$0.artistSnapshots.isEmpty }.count
        let albumIDCount = tracks.lazy.filter { $0.albumSnapshot != nil }.count
        let denominator = max(trackCount, 1)
        logger.debug(
            "mapped source=\(source.rawValue, privacy: .public) page=\(page, privacy: .public) tracks=\(trackCount, privacy: .public) artists=\(artists.count, privacy: .public) albums=\(albums.count, privacy: .public) artwork_pct=\(artworkCount * 100 / denominator, privacy: .public) artist_id_pct=\(artistIDCount * 100 / denominator, privacy: .public) album_id_pct=\(albumIDCount * 100 / denominator, privacy: .public)"
        )
        #endif
    }

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Miulu",
        category: "CatalogResponse"
    )
}
