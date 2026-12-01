import SwiftUI

/// A status mark beside the title; favorite actions remain in the song menu.
struct FavoriteTrackTitle: View {
    let title: String
    let isFavorite: Bool
    var lineLimit = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .lineLimit(lineLimit)
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isFavorite ? "已喜欢" : "")
    }
}
