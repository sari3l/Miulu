import SwiftUI

struct SearchLandingView: View {
    let source: CatalogSource
    @Environment(SearchState.self) private var search
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme
    @State private var presentation = SearchLandingPresentation()
    @State private var retryRevision = 0

    private struct LoadRequest: Equatable {
        let source: CatalogSource
        let revision: Int
        let availability: Int
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: sectionSpacing) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("最近搜索").font(.title2.bold())
                        Spacer()
                        if !search.activeRecentQueries.isEmpty {
                            Button("清除", action: search.clearRecentSearches)
                                .buttonStyle(.plain)
                                .foregroundStyle(appTheme.accentText(in: colorScheme))
                                .accessibilityLabel("清除最近搜索")
                        }
                    }
                    if search.activeRecentQueries.isEmpty {
                        Text("搜索过的内容会显示在这里")
                            .foregroundStyle(.secondary).padding(.vertical, 16)
                    } else {
                        ScrollView(.horizontal) {
                            HStack(spacing: 12) {
                                ForEach(search.activeRecentQueries, id: \.self) { query in
                                    if let item = search.recentResult(for: query) {
                                        BestSearchResultCard(item: item, sourceTracks: [], size: .compact)
                                            .frame(width: 224)
                                    } else {
                                        Button { search.submitSearch(query) } label: {
                                            SearchResultCardLabel(title: query, subtitle: "搜索关键词", size: .compact) {
                                                Image(systemName: "magnifyingglass")
                                                    .font(.title2).foregroundStyle(.secondary)
                                                    .frame(width: SearchResultCardSize.compact.artworkSize, height: SearchResultCardSize.compact.artworkSize)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .frame(width: 224)
                                    }
                                }
                            }
                        }.scrollIndicators(.hidden)
                    }
                }
                VStack(alignment: .leading, spacing: 18) {
                    Text("类别浏览").font(.title2.bold())
                    if presentation.isLoading {
                        SearchBrowseGrid(minimumCardWidth: 190, maximumCardWidth: 300) {
                            ForEach(0..<8, id: \.self) { _ in
                                SkeletonBlock(cornerRadius: 14).aspectRatio(1.7, contentMode: .fit)
                            }
                        }
                        .accessibilityLabel("正在加载类别")
                    } else if let errorMessage = presentation.errorMessage {
                        ContentUnavailableView {
                            Label("类别加载失败", systemImage: "wifi.exclamationmark")
                        } description: { Text(errorMessage) } actions: {
                            Button("重试") { retryRevision += 1 }
                        }
                    } else if presentation.categories.isEmpty {
                        Text("\(source.displayName)暂未提供可浏览的类别")
                            .foregroundStyle(.secondary).padding(.vertical, 24)
                    } else {
                        SearchBrowseGrid(minimumCardWidth: 190, maximumCardWidth: 300) {
                            ForEach(presentation.categories) { category in
                                NavigationLink(value: Route.searchCategory(category)) {
                                    SearchCategoryCard(category: category)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(SearchBrowseGridMetrics.pageInset)
        }
        .task(id: LoadRequest(source: source, revision: retryRevision, availability: search.refreshRevision)) {
            await presentation.load(source: source, forceRefresh: source == .appleMusic || retryRevision > 0) {
                if $0 == .appleMusic {
                    if let categories = try? await SearchBrowseDirectory.shared.categories(source: .appleMusic), !categories.isEmpty {
                        return categories
                    }
                    try Task.checkCancellation()
                }
                do { return try await SearchBrowseDirectory.shared.categories(source: .qq) }
                catch {
                    try Task.checkCancellation()
                    return try await SearchBrowseDirectory.shared.categories(source: .netease)
                }
            }
        }
    }

    private var sectionSpacing: CGFloat {
#if os(iOS)
        24
#else
        32
#endif
    }


}

private struct SearchCategoryCard: View {
    let category: SearchBrowseCategory
    @State private var artworkURL: String?

    private var colors: [String] {
#if os(iOS)
        switch category.group {
        case "语种": ["466D8C", "2C455D"]
        case "风格", "流派": ["7B679E", "494061"]
        case "场景": ["428078", "2C515C"]
        case "情感", "心情": ["5879A9", "354866"]
        default: ["AC7960", "68493E"]
        }
#else
        switch category.group {
        case "语种": ["EC547D", "B33261"]
        case "风格", "流派": ["8470CB", "544297"]
        case "场景": ["45958D", "255D6C"]
        case "情感", "心情": ["6090CE", "435A98"]
        default: ["CA8664", "96544A"]
        }
#endif
    }

    var body: some View {
        CategoryCard(title: category.title, seed: category.id, colors: (colors + colors).map { ColorHex($0) }, artworkURL: artworkURL)
            .accessibilityLabel("\(category.group)，\(category.title)")
            .task(id: category.id) {
                let url = await SearchBrowseDirectory.shared.artwork(for: category)
                guard !Task.isCancelled else { return }
                artworkURL = url
            }
    }
}

struct SearchCategoryView: View {
    let category: SearchBrowseCategory
    @State private var playlists: [MusicPlaylistSnapshot] = []
    @State private var nextPage = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            SearchBrowseGrid(minimumCardWidth: 180, maximumCardWidth: 260, desktopRowSpacing: 24) {
                ForEach(playlists) { playlist in
                    MusicArtworkNavigationLink(value: Route.searchPlaylist(playlist), matchesArtworkOnly: true) {
                        VStack(alignment: .leading, spacing: 8) {
                            ArtworkView(seed: playlist.id, url: playlist.artworkURL, cornerRadius: 10, targetSize: 400)
                                .aspectRatio(1, contentMode: .fit)
                                .musicArtworkSource()
                            Text(MusicDisplayText.simplified(playlist.title)).font(.headline).lineLimit(2)
                            Text(MusicDisplayText.simplified(playlist.subtitle)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.buttonStyle(.plain)
                }
            }.padding(SearchBrowseGridMetrics.pageInset)
            if let errorMessage {
                VStack(spacing: 12) {
                    Text(errorMessage).foregroundStyle(.secondary)
                    Button("重试") { Task { await loadMore() } }
                }.padding()
            } else if isLoading {
                ProgressView("正在加载歌单…").padding()
            } else if playlists.isEmpty {
                ContentUnavailableView("暂无歌单", systemImage: "music.note.list")
            } else if hasMore {
                Button("加载更多") { Task { await loadMore() } }.padding()
            }
        }
        .navigationTitle(category.title)
        .task { if playlists.isEmpty { await loadMore() } }
    }

    private func loadMore() async {
        guard !isLoading, hasMore else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let result = try await SearchBrowseService().playlists(category: category, page: nextPage)
            try Task.checkCancellation()
            let known = Set(playlists.map(\.id))
            let additions = result.filter { !known.contains($0.id) }
            playlists += additions
            hasMore = result.count >= 30 && !additions.isEmpty
            nextPage += 1
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

private enum SearchBrowseGridMetrics {
    static var pageInset: CGFloat {
#if os(iOS)
        20
#else
        24
#endif
    }
}

/// Phone categories and their playlist destinations share the same two-column
/// rhythm. Accessibility sizes use one column to keep titles readable.
private struct SearchBrowseGrid<Content: View>: View {
    let minimumCardWidth: CGFloat
    let maximumCardWidth: CGFloat
    var desktopRowSpacing: CGFloat = 18
    @ViewBuilder let content: Content
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
#endif

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: rowSpacing) {
            content
        }
    }

    private var rowSpacing: CGFloat {
#if os(iOS)
        spacing
#else
        desktopRowSpacing
#endif
    }

    private var columns: [GridItem] {
#if os(iOS)
        if horizontalSizeClass == .compact {
            return Array(
                repeating: GridItem(.flexible(minimum: 0), spacing: spacing),
                count: dynamicTypeSize.isAccessibilitySize ? 1 : 2
            )
        }
#endif
        return [GridItem(.adaptive(minimum: minimumCardWidth, maximum: maximumCardWidth), spacing: spacing)]
    }

    private var spacing: CGFloat {
#if os(iOS)
        12
#else
        20
#endif
    }
}
