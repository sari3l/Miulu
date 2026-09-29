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
    private var artworkLoads: [String: Task<String?, Never>] = [:]
    private var artworkSlots = 0
    private var artworkWaiters: [CheckedContinuation<Void, Never>] = []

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
        if let cached = artworkCache[category.id], cached.expires > .now { return cached.url }
        if let task = artworkLoads[category.id] { return await task.value }
        let task = Task {
            await acquireArtworkSlot()
            defer { releaseArtworkSlot() }
            return try? await fetchArtwork(category)
        }
        artworkLoads[category.id] = task
        let url = await task.value
        artworkLoads[category.id] = nil
        artworkCache[category.id] = (.now.addingTimeInterval(url == nil ? 60 : 86_400), url)
        return url
    }

    private func acquireArtworkSlot() async {
        if artworkSlots < 4 { artworkSlots += 1 }
        else { await withCheckedContinuation { artworkWaiters.append($0) } }
    }

    private func releaseArtworkSlot() {
        if artworkWaiters.isEmpty { artworkSlots -= 1 }
        else { artworkWaiters.removeFirst().resume() }
    }
}
