import Foundation
import Observation

nonisolated struct CatalogTrackDerivedValue: Sendable {
    let artists: [RelatedArtistValue]
    let totalDuration: Double

    static func make(_ tracks: [MusicTrackSnapshot]) throws -> Self {
        try Task.checkCancellation()
        let artists = RelatedArtistValue.catalog(in: tracks)
        let duration = tracks.reduce(0) { $0 + max(0, $1.duration) }
        try Task.checkCancellation()
        return .init(artists: artists, totalDuration: duration)
    }
}

@MainActor @Observable
final class CatalogTrackDerivedPresentation {
    private(set) var artists: [RelatedArtistItem] = []
    private(set) var totalDuration: Double = 0
    private(set) var loadedRevision: UUID?
    @ObservationIgnored private var loadID: UUID?
    @ObservationIgnored private(set) var buildCount = 0

    func load(_ tracks: [MusicTrackSnapshot], revision: UUID,
              derive: @escaping @Sendable ([MusicTrackSnapshot]) async throws -> CatalogTrackDerivedValue = { try CatalogTrackDerivedValue.make($0) }) async {
        guard !Task.isCancelled else { return }
        if loadedRevision == revision {
            // Returning to a completed revision also revokes any pending newer
            // request; its late result must not replace the reused snapshot.
            loadID = nil
            return
        }
        let id = UUID(); loadID = id
        let work = Task.detached(priority: .userInitiated) { try await derive(tracks) }
        do {
            let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, loadID == id else { return }
            artists = result.artists.map(RelatedArtistItem.init)
            totalDuration = result.totalDuration; loadedRevision = revision; buildCount += 1
        } catch { /* A changed source or disappearance cancels obsolete work. */ }
    }
}
