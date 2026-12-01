import SwiftUI
import SwiftData

/// Favorites are changed only after the database permit is acquired. The UI
/// receives a read-only value and a persistent identity, never a writing Binding.
struct LibraryFavoriteButton: View {
    let target: CatalogFavoriteStore.LocalTarget
    let isFavorite: Bool
    let name: String
    var usesToolbarStyle = false
    @Environment(\.appTheme) private var appTheme
    @Environment(\.modelContext) private var context
    @State private var errorMessage: String?
    @State private var operationID: UUID?

    var body: some View {
        Group {
            if usesToolbarStyle { favoriteButton }
            else { favoriteButton.buttonStyle(.plain) }
        }
        .disabled(operationID != nil)
        .accessibilityLabel("\(isFavorite ? "取消收藏" : "收藏")\(name)")
        .help(isFavorite ? "取消收藏" : "收藏")
        .onChange(of: target) { retirePresentation() }
        .onChange(of: ObjectIdentifier(context)) { retirePresentation() }
        .onDisappear { retirePresentation() }
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private var favoriteButton: some View {
        Button(action: toggle) {
            Label("\(isFavorite ? "取消收藏" : "收藏")\(name)", systemImage: isFavorite ? "star.fill" : "star")
                .labelStyle(.iconOnly)
                .foregroundStyle(isFavorite ? appTheme.accentForeground : Color.primary)
        }
    }

    private func toggle() {
        guard operationID == nil else { return }
        let id = UUID()
        let requestedTarget = target
        let requestedContext = context
        let desired = !isFavorite
        operationID = id
        // An accepted command outlives this row. Navigation only retires its
        // UI publication, while the captured context and target stay unchanged.
        Task { @MainActor in
            defer { if operationID == id { operationID = nil } }
            do { try await CatalogFavoriteStore.setFavorite(desired, for: requestedTarget, in: requestedContext) }
            catch is CancellationError { return }
            catch {
                guard operationID == id, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func retirePresentation() {
        operationID = nil
        errorMessage = nil
    }
}

/// Keeps fallback identity preparation tied to the route and read context.
nonisolated struct AlbumFavoriteRequestKey: Hashable {
    let albumID: String
    let context: ObjectIdentifier
    let snapshotID: UUID
}
