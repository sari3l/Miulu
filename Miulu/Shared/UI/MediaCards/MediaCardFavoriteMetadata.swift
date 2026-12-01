import SwiftUI

/// An overlay keeps the favorite button outside the card's NavigationLink.
struct MediaCardFavoriteMetadata: View {
    let title: String
    let subtitle: String
    let target: CatalogFavoriteStore.LocalTarget
    let isFavorite: Bool
    let isHovering: Bool
    @FocusState private var isFavoriteFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Text(MusicDisplayText.simplified(title))
                        .fixedSize(horizontal: true, vertical: false)
                        .allowsHitTesting(false)
                    favoriteButton
                }
                HStack(spacing: 6) {
                    HoverScrollingTitle(title: title, isActive: isHovering || isFavoriteFocused)
                        .allowsHitTesting(false)
                    favoriteButton
                }
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(MusicDisplayText.simplified(subtitle))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .allowsHitTesting(false)
        }
    }

    private var favoriteButton: some View {
        LibraryFavoriteButton(target: target, isFavorite: isFavorite, name: title)
            .foregroundStyle(.tint)
            .frame(width: 20)
            .fixedSize(horizontal: true, vertical: false)
            .focused($isFavoriteFocused)
            .opacity(showsFavorite ? 1 : 0)
            .allowsHitTesting(showsFavorite)
            .animation(.easeInOut(duration: 0.15), value: showsFavorite)
    }

    private var showsFavorite: Bool {
#if os(macOS)
        isFavorite || isHovering || isFavoriteFocused
#else
        true
#endif
    }
}

/// Animate only the overflowing, hovered label. No per-frame model updates or timer.
private struct HoverScrollingTitle: View {
    let title: String
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var isScrolling = false

    var body: some View {
        Text(MusicDisplayText.simplified(title))
            .lineLimit(1)
            .hidden()
            .overlay {
                GeometryReader { geometry in
                    let overflow = max(0, textWidth - geometry.size.width)
                    Text(MusicDisplayText.simplified(title))
                        .fixedSize(horizontal: true, vertical: false)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                        .offset(x: isScrolling ? -overflow : 0)
                        .task(id: ScrollState(title: title, overflow: overflow, active: isActive && !reduceMotion)) {
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { isScrolling = false }
                            guard isActive, !reduceMotion, overflow > 1 else { return }
                            do { try await Task.sleep(for: .seconds(1)) }
                            catch { return }
                            withAnimation(.linear(duration: max(1.5, overflow / 28)).delay(1).repeatForever(autoreverses: true)) {
                                isScrolling = true
                            }
                        }
                }
                .clipped()
            }
            .accessibilityLabel(title)
    }

    private struct ScrollState: Equatable {
        let title: String
        let overflow: CGFloat
        let active: Bool
    }
}
