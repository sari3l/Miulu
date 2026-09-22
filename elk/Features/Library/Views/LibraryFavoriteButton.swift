import SwiftUI
import SwiftData

/// Artist and album favorites belong to the local identity, independently of songs.
struct LibraryFavoriteButton: View {
    @Binding var isFavorite: Bool
    let name: String
    var usesToolbarStyle = false
    @Environment(\.appTheme) private var appTheme
    @Environment(\.modelContext) private var context
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if usesToolbarStyle {
                favoriteButton
            } else {
                favoriteButton.buttonStyle(.plain)
            }
        }
        .accessibilityLabel("\(isFavorite ? "取消收藏" : "收藏")\(name)")
        .help(isFavorite ? "取消收藏" : "收藏")
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private var favoriteButton: some View {
        Button {
            let previous = isFavorite
            isFavorite.toggle()
            do { try context.save() }
            catch {
                isFavorite = previous
                errorMessage = error.localizedDescription
            }
        } label: {
            Label("\(isFavorite ? "取消收藏" : "收藏")\(name)", systemImage: isFavorite ? "star.fill" : "star")
                .labelStyle(.iconOnly)
                .foregroundStyle(isFavorite ? appTheme.accentForeground : Color.primary)
        }
    }
}
