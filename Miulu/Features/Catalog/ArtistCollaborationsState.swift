import Foundation
import Observation

@MainActor @Observable
final class ArtistCollaborationsState {
    private(set) var collaborators: [ArtistCollaborator] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    var hasMore: Bool { !pending.isEmpty }

    @ObservationIgnored private let store: ArtistCollaborationStore
    @ObservationIgnored private var artist: MusicArtistSnapshot?
    @ObservationIgnored private var pending: [ArtistPage] = []
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var loadedInitialBatch = false

    private struct ArtistPage {
        let id: CatalogEntityID
        var nextPage = 1
        var seen = Set<String>()
    }

    init(store: ArtistCollaborationStore = .shared) { self.store = store }

    func prepare(for artist: MusicArtistSnapshot, seeds: [MusicTrackSnapshot], sources: [CatalogEntityID]) async {
        if self.artist?.id != artist.id {
            generation = UUID()
            self.artist = artist
            collaborators = []
            pending = sources.map { ArtistPage(id: $0) }
            loadedInitialBatch = false
            errorMessage = nil
            isLoading = false
        }
        let request = generation
        let graphGeneration = store.recordingGeneration()
        guard await store.record(seeds, ifGeneration: graphGeneration) else { return }
        let cached = await store.collaborators(of: artist)
        guard request == generation, !Task.isCancelled else { return }
        collaborators = cached
    }

    func loadInitialBatch(using fetch: @Sendable (CatalogEntityID, Int, Int) async throws -> MusicCatalogPage<MusicTrackSnapshot>) async {
        guard !loadedInitialBatch else { return }
        let completed = await loadMore(using: fetch)
        if completed, !Task.isCancelled, errorMessage == nil { loadedInitialBatch = true }
    }

    /// Page the preferred working provider. Other known mappings are fallbacks,
    /// not extra catalogues that every artist visit must scan.
    @discardableResult
    func loadMore(using fetch: @Sendable (CatalogEntityID, Int, Int) async throws -> MusicCatalogPage<MusicTrackSnapshot>) async -> Bool {
        guard let artist, !isLoading, !pending.isEmpty else { return false }
        let request = generation
        isLoading = true
        errorMessage = nil
        defer { if request == generation { isLoading = false } }
        var failed = Set<CatalogEntityID>()
        for _ in 0..<4 {
            guard request == generation, !Task.isCancelled,
                  let index = pending.firstIndex(where: { !failed.contains($0.id) }) else { break }
            var cursor = pending[index]
            do {
                let graphGeneration = store.recordingGeneration()
                let page = try await fetch(cursor.id, cursor.nextPage, 50)
                try Task.checkCancellation()
                guard request == generation else { return false }
                // Never synthesize a relationship to the page's artist: only
                // actual credited coappearances can create graph edges.
                guard await store.record(page.items, ifGeneration: graphGeneration) else { return false }
                let items = await store.collaborators(of: artist)
                try Task.checkCancellation()
                guard request == generation else { return false }
                collaborators = items
                pending.removeAll()
                let newIDs = Set(page.items.map(\.id)).subtracting(cursor.seen)
                if page.hasMore, !newIDs.isEmpty {
                    cursor.seen.formUnion(newIDs)
                    cursor.nextPage += 1
                    pending.append(cursor)
                }
            } catch is CancellationError {
                return false
            } catch {
                guard request == generation, !Task.isCancelled else { return false }
                failed.insert(cursor.id)
                errorMessage = "部分合作艺人暂时未能加载，可以重试。"
            }
        }
        return request == generation && !Task.isCancelled
    }
}
