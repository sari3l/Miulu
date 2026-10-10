import Foundation

/// Category endpoints provide names, not artwork. Use a real playlist from the
/// same category, fetched lazily, rather than assigning unrelated stock covers.
actor SearchBrowseDirectory {
    static let shared = SearchBrowseDirectory(
        fetchCategories: { try await SearchBrowseService().categories(source: $0) ?? [] },
        fetchArtwork: {
            try await SearchBrowseService().playlists(category: $0, page: 0, limit: 1).first?.artworkURL
        }
    )

    private let fetchCategories: @Sendable (CatalogSource) async throws -> [SearchBrowseCategory]
    private let fetchArtwork: @Sendable (SearchBrowseCategory) async throws -> String?
    private var categoriesCache: [CatalogSource: (date: Date, items: [SearchBrowseCategory])] = [:]
    private var categoryLoads: [CatalogSource: Task<[SearchBrowseCategory], Error>] = [:]
    private var artworkCache: [String: (expires: Date, url: String?)] = [:]
    private struct ArtworkLoad {
        let id: UUID
        let task: Task<String?, Never>
        var consumers: Set<UUID>
    }
    private var artworkLoads: [String: ArtworkLoad] = [:]
    private let artworkGate = ArtworkRequestGate(limit: 4)

    init(
        fetchCategories: @escaping @Sendable (CatalogSource) async throws -> [SearchBrowseCategory],
        fetchArtwork: @escaping @Sendable (SearchBrowseCategory) async throws -> String?
    ) {
        self.fetchCategories = fetchCategories
        self.fetchArtwork = fetchArtwork
    }

    func categories(source: CatalogSource) async throws -> [SearchBrowseCategory] {
        if let cached = categoriesCache[source], Date.now.timeIntervalSince(cached.date) < 86_400 {
            return cached.items
        }
        if let task = categoryLoads[source] { return try await task.value }
        let task = Task { try await fetchCategories(source) }
        categoryLoads[source] = task
        defer { categoryLoads[source] = nil }
        do {
            let items = try await task.value
            categoriesCache[source] = (.now, items)
            return items
        } catch {
            if let cached = categoriesCache[source] { return cached.items }
            throw error
        }
    }

    func artwork(for category: SearchBrowseCategory) async -> String? {
        guard !Task.isCancelled else { return nil }
        if let cached = artworkCache[category.id], cached.expires > .now { return cached.url }
        let consumerID = UUID()
        let load: ArtworkLoad
        if var existing = artworkLoads[category.id] {
            existing.consumers.insert(consumerID)
            artworkLoads[category.id] = existing
            load = existing
        } else {
            let gate = artworkGate
            let fetchArtwork = fetchArtwork
            let task = Task {
                try? await gate.withPermit {
                    try await fetchArtwork(category)
                }
            }
            load = ArtworkLoad(id: UUID(), task: task, consumers: [consumerID])
            artworkLoads[category.id] = load
        }
        let url = await withTaskCancellationHandler {
            await load.task.value
        } onCancel: {
            Task { await self.cancelArtworkConsumer(consumerID, categoryID: category.id, loadID: load.id) }
        }
        guard !Task.isCancelled else {
            cancelArtworkConsumer(consumerID, categoryID: category.id, loadID: load.id)
            return nil
        }
        if artworkLoads[category.id]?.id == load.id {
            artworkLoads[category.id] = nil
            artworkCache[category.id] = (.now.addingTimeInterval(url == nil ? 60 : 86_400), url)
        }
        return url
    }

    private func cancelArtworkConsumer(_ consumerID: UUID, categoryID: String, loadID: UUID) {
        guard var load = artworkLoads[categoryID], load.id == loadID else { return }
        load.consumers.remove(consumerID)
        if load.consumers.isEmpty {
            artworkLoads[categoryID] = nil
            load.task.cancel()
        } else {
            artworkLoads[categoryID] = load
        }
    }
}
