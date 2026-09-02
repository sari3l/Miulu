import SwiftUI

struct SearchView: View {
    @Environment(SearchState.self) private var search

    var body: some View {
        @Bindable var search = search

        ScrollView {
            if let source = search.activeSource {
                if query.isEmpty {
                    SourceSearchPrompt(
                        source: source
                    )
                } else {
                    SearchResultsContent(
                        query: query,
                        source: source,
                        remoteResults: search.remoteResults,
                        isLoading: search.isLoading
                    )
                }
            }
        }
        .navigationTitle("搜索")
#if !os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            if search.showsSourceSwitcher {
                HStack {
                    Spacer(minLength: 0)
                    SearchSourceSwitcher(
                        selection: $search.selectedSource,
                        sources: search.availableSources
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
#endif
        .task(id: search.loadRequest) {
            await search.refreshRemoteResults()
        }
    }

    private var query: String {
        search.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct SearchSourceSwitcher: View {
    @Binding var selection: CatalogSource?
    let sources: [CatalogSource]

    var body: some View {
        Picker("音乐来源", selection: $selection) {
            ForEach(sources) { source in
                Text(source.displayName)
                    .tag(source as CatalogSource?)
            }
        }
        .pickerStyle(.palette)
        .labelsHidden()
        .accessibilityLabel("搜索音乐来源")
        .glassEffect()
    }
}

private struct SourceSearchPrompt: View {
    let source: CatalogSource

    var body: some View {
        ContentUnavailableView(
            "搜索\(source.displayName)",
            systemImage: source.systemImage,
            description: Text("在搜索框中输入歌曲、艺人或歌词关键词")
        )
        .frame(maxWidth: .infinity, minHeight: 360)
    }
}
