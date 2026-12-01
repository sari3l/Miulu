import SwiftUI

private enum ShelfMetrics {
    static let horizontalInset: CGFloat = 20
    static let bottomInset: CGFloat = 8
    static let minimumCardWidth: CGFloat = 160
    static let maximumVisibleCards = 6
    static let spacing: CGFloat = 16
}

struct Shelf<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    var minimumCardWidth: CGFloat
    var maximumVisibleCards: Int
    var spacing: CGFloat
    var showsTitleChevron: Bool

    private let titleRoute: Route?
    private let titleAction: (() -> Void)?
    private let card: (Item) -> Card
    @State private var availableWidth: CGFloat = 0

    init(
        title: String,
        items: [Item],
        minimumCardWidth: CGFloat = ShelfMetrics.minimumCardWidth,
        maximumVisibleCards: Int = ShelfMetrics.maximumVisibleCards,
        spacing: CGFloat = ShelfMetrics.spacing,
        showsTitleChevron: Bool = false,
        titleRoute: Route? = nil,
        titleAction: (() -> Void)? = nil,
        @ViewBuilder card: @escaping (Item) -> Card
    ) {
        self.title = title
        self.items = items
        self.minimumCardWidth = max(1, minimumCardWidth)
        self.maximumVisibleCards = max(1, maximumVisibleCards)
        self.spacing = max(0, spacing)
        self.showsTitleChevron = showsTitleChevron
        self.titleRoute = titleRoute
        self.titleAction = titleAction
        self.card = card
    }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if !title.isEmpty {
                    sectionTitle
                        .padding(.horizontal, ShelfMetrics.horizontalInset)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: spacing) {
                        ForEach(items) { item in
                            card(item)
                                .frame(width: cardWidth, alignment: .topLeading)
                        }
                    }
                    .padding(.horizontal, ShelfMetrics.horizontalInset)
                    .padding(.bottom, ShelfMetrics.bottomInset)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                guard abs(newWidth - availableWidth) >= 2 else { return }
                availableWidth = newWidth
            }
        }
    }

    @ViewBuilder
    private var sectionTitle: some View {
        if let titleRoute {
            NavigationLink(value: titleRoute) {
                titleLabel
            }
            .buttonStyle(.plain)
        } else if let titleAction {
            Button(action: titleAction) {
                titleLabel
            }
            .buttonStyle(.plain)
        } else {
            titleLabel
        }
    }

    private var titleLabel: some View {
        HStack(spacing: 7) {
            Text(MusicDisplayText.simplified(title))
                .font(.title2.weight(.bold))

            if showsTitleChevron {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var cardWidth: CGFloat {
        guard availableWidth > 0 else { return minimumCardWidth }

        let horizontalPadding = ShelfMetrics.horizontalInset * 2
        let contentWidth = max(minimumCardWidth, availableWidth - horizontalPadding)
        let requestedColumns = Int(
            floor((contentWidth + spacing) / (minimumCardWidth + spacing))
        )
        let columnCount = min(
            max(1, maximumVisibleCards),
            max(1, requestedColumns)
        )
        let totalSpacing = spacing * CGFloat(columnCount - 1)
        return max(minimumCardWidth, (contentWidth - totalSpacing) / CGFloat(columnCount))
    }
}

struct ResponsiveMediaGrid<Item: Identifiable, Content: View>: View {
    let items: [Item]
    var minimumCardWidth: CGFloat
    var maximumColumns: Int
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    private let content: (Item) -> Content
    @State private var availableWidth: CGFloat = 0

    init(
        items: [Item],
        minimumCardWidth: CGFloat = 160,
        maximumColumns: Int = 6,
        horizontalSpacing: CGFloat = 16,
        verticalSpacing: CGFloat = 20,
        @ViewBuilder content: @escaping (Item) -> Content
    ) {
        self.items = items
        self.minimumCardWidth = max(1, minimumCardWidth)
        self.maximumColumns = max(1, maximumColumns)
        self.horizontalSpacing = max(0, horizontalSpacing)
        self.verticalSpacing = max(0, verticalSpacing)
        self.content = content
    }

    var body: some View {
        LazyVGrid(
            columns: columns,
            alignment: .leading,
            spacing: verticalSpacing
        ) {
            ForEach(items) { item in
                content(item)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            guard abs(newWidth - availableWidth) >= 2 else { return }
            availableWidth = newWidth
        }
    }

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(
                .flexible(minimum: 0, maximum: .infinity),
                spacing: horizontalSpacing,
                alignment: .top
            ),
            count: columnCount
        )
    }

    private var columnCount: Int {
        guard availableWidth > 0 else { return 1 }
        let fittingColumns = Int(
            floor((availableWidth + horizontalSpacing) / (minimumCardWidth + horizontalSpacing))
        )
        return min(max(1, maximumColumns), max(1, fittingColumns))
    }
}

struct CenteredContentState<Content: View>: View {
    var topInset: CGFloat = 0
    private let content: Content

    init(
        topInset: CGFloat = 0,
        @ViewBuilder content: () -> Content
    ) {
        self.topInset = max(0, topInset)
        self.content = content()
    }

    var body: some View {
        content
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: .center
            )
            .padding(.top, topInset)
    }
}
