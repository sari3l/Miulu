import Foundation
import Observation

@Observable @MainActor
final class SearchLandingPresentation {
    private(set) var categories: [SearchBrowseCategory] = []
    private(set) var isLoading = true
    private(set) var errorMessage: String?
    @ObservationIgnored private var loadedSource: CatalogSource?
    @ObservationIgnored private var loadID: UUID?

    func load(source: CatalogSource, forceRefresh: Bool = false,
              fetch: (CatalogSource) async throws -> [SearchBrowseCategory]) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        loadID = id
        guard forceRefresh || loadedSource != source else {
            isLoading = false
            loadID = nil
            return
        }
        // This marker describes the content we retain, never a source whose
        // content has already been discarded for a different request.
        loadedSource = nil
        categories = []
        errorMessage = nil
        isLoading = true
        defer {
            if loadID == id {
                loadID = nil
                isLoading = false
            }
        }
        do {
            let result = try await fetch(source)
            try Task.checkCancellation()
            guard loadID == id else { return }
            categories = result
            loadedSource = source
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, loadID == id else { return }
            errorMessage = error.localizedDescription
        }
    }
}
