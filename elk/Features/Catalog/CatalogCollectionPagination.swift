import Foundation
import Observation

nonisolated struct CatalogCollectionPage<Item: Sendable>: Sendable {
    let items: [Item]
    let hasMore: Bool
}

/// Navigation disappearance invalidates only pending work. The committed pages
/// and cursor belong to the route and survive an appearance of that same route.
@Observable @MainActor
final class CatalogCollectionPagination<Request: Equatable, Item: Identifiable & Sendable> {
    private(set) var items: [Item] = []
    private(set) var nextPage = 1
    private(set) var hasMore = true
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    @ObservationIgnored private var request: Request?
    @ObservationIgnored private var loadID: UUID?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var needsResume = false

    @discardableResult
    func prepare(_ request: Request, seed: [Item] = [], nextPage: Int = 1, hasMore: Bool = true) -> Bool {
        guard self.request != request else {
            isActive = true
            return self.hasMore && (needsResume || items.isEmpty)
        }
        cancelLoading()
        self.request = request
        isActive = true
        items = seed
        self.nextPage = nextPage
        self.hasMore = hasMore
        errorMessage = nil
        needsResume = false
        return hasMore && seed.isEmpty
    }

    func cancelLoading() {
        needsResume = needsResume || isLoading
        isActive = false
        loadID = nil
        isLoading = false
    }

    func loadNext(for request: Request,
                  fetch: (Int) async throws -> CatalogCollectionPage<Item>,
                  merge: ([Item], [Item]) async -> [Item]) async {
        guard !Task.isCancelled, isActive, self.request == request, hasMore, !isLoading else { return }
        let id = UUID()
        let pageNumber = nextPage
        loadID = id
        isLoading = true
        needsResume = false
        errorMessage = nil
        defer {
            if loadID == id {
                if Task.isCancelled { needsResume = true }
                loadID = nil
                isLoading = false
            }
        }
        do {
            let page = try await fetch(pageNumber)
            try Task.checkCancellation()
            guard loadID == id, self.request == request else { return }
            let merged = await merge(items, page.items)
            try Task.checkCancellation()
            guard loadID == id, self.request == request else { return }
            items = merged
            nextPage = pageNumber + 1
            hasMore = page.hasMore
        } catch is CancellationError {
            if loadID == id { needsResume = true }
        } catch {
            guard !Task.isCancelled, loadID == id, self.request == request else { return }
            errorMessage = error.localizedDescription
        }
    }
}
