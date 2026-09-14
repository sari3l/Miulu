import SwiftUI

enum SearchResultCardSize {
    case regular
    case compact

    var height: CGFloat { self == .compact ? 70 : 78 }
    var artworkSize: CGFloat { self == .compact ? 42 : 52 }
    var padding: CGFloat { self == .compact ? 14 : 12 }
}

/// Shared layout for best results and recent searches.
struct SearchResultCardLabel<Artwork: View>: View {
    let title: String
    let subtitle: String
    var size: SearchResultCardSize = .regular
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        HStack(spacing: 12) {
            artwork()
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .layoutPriority(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(size.padding)
        .frame(maxWidth: .infinity, minHeight: size.height, maxHeight: size.height)
        .background(.quaternary.opacity(0.7), in: .rect(cornerRadius: 10))
    }
}
