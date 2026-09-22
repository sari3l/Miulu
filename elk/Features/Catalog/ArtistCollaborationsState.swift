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
        await store.record(seeds)
        let cached = await store.collaborators(of: artist)
        guard request == generation, !Task.isCancelled else { return }
        collaborators = cached
    }

    func loadInitialBatch(using fetch: @Sendable (CatalogEntityID, Int, Int) async throws -> MusicCatalogPage<MusicTrackSnapshot>) async {
        guard !loadedInitialBatch else { return }
        await loadMore(using: fetch)
        if !Task.isCancelled, errorMessage == nil { loadedInitialBatch = true }
    }

    /// Round-robin mapped providers in bounded batches. Slow scans never delay
    /// the artist header/ranking, and further pages do not replace that ranking.
    func loadMore(using fetch: @Sendable (CatalogEntityID, Int, Int) async throws -> MusicCatalogPage<MusicTrackSnapshot>) async {
        guard let artist, !isLoading, !pending.isEmpty else { return }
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
                let page = try await fetch(cursor.id, cursor.nextPage, 50)
                try Task.checkCancellation()
                guard request == generation else { return }
                // Never synthesize a relationship to the page's artist: only
                // actual credited coappearances can create graph edges.
                await store.record(page.items)
                let items = await store.collaborators(of: artist)
                try Task.checkCancellation()
                guard request == generation else { return }
                collaborators = items
                pending.remove(at: index)
                let newIDs = Set(page.items.map(\.id)).subtracting(cursor.seen)
                if page.hasMore, !newIDs.isEmpty {
                    cursor.seen.formUnion(newIDs)
                    cursor.nextPage += 1
                    pending.append(cursor)
                }
            } catch is CancellationError {
                return
            } catch {
                guard request == generation, !Task.isCancelled else { return }
                failed.insert(cursor.id)
                errorMessage = "部分合作艺人暂时未能加载，可以重试。"
            }
        }
    }
}
