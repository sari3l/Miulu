import Foundation
import SwiftUI

struct SearchView: View {
    @Environment(SearchState.self) private var search

    var body: some View {
        @Bindable var search = search

        Group {
            if let source = search.activeSource {
                if search.submittedQuery.isEmpty {
                    CenteredContentState {
                        SourceSearchPrompt(source: source)
                    }
                } else {
                    ScrollView {
                        SearchResultsContent(
                            query: search.submittedQuery,
                            source: source,
                            remoteResults: search.remoteResults,
                            isLoading: search.isLoading
                        )
                    }
                }
            } else {
                CenteredContentState {
                    ContentUnavailableView(
                        "没有可用的音乐服务",
                        systemImage: "music.note.list",
                        description: Text("请先连接音乐服务，再开始搜索。")
                    )
                }
            }
        }
        .navigationTitle("搜索")
#if !os(macOS)
        .searchable(text: $search.text, prompt: "歌曲、艺人、歌词")
        .onSubmit(of: .search) {
            search.submitSearch()
        }
        .searchSuggestions {
            ForEach(displayedSuggestions) { suggestion in
                Button {
                    search.submitSearch(suggestion.query)
                } label: {
                    SearchSuggestionRow(suggestion: suggestion)
                }
                .searchCompletion(suggestion.query)
            }
        }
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
        .task(id: search.suggestionLoadRequest) {
            await search.refreshSearchSuggestions()
        }
    }

    private var displayedSuggestions: [MusicSearchSuggestion] {
        SearchSuggestionPresentation.make(
            query: search.inputQuery,
            source: search.activeSource,
            providerSuggestions: search.suggestions
        )
    }
}

#if os(macOS)
struct MacSearchToolbar: View {
    @Environment(SearchState.self) private var search
    @Binding var searchFieldFrame: CGRect

    var body: some View {
        @Bindable var search = search

        ToolbarSearchField(
            text: $search.text,
            prompt: "搜索",
            clearAccessibilityLabel: "清除搜索",
            width: 336,
            height: 32,
            onSubmit: {
                search.submitSearch()
            }
        )
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { newFrame in
            searchFieldFrame = newFrame
        }
    }
}

struct MacSearchSuggestionsOverlay: View {
    @Environment(SearchState.self) private var search
    let searchFieldFrame: CGRect

    var body: some View {
        if search.hasPendingQuery,
           !search.inputQuery.isEmpty,
           searchFieldFrame.width > 0 {
            let suggestions = SearchSuggestionPresentation.make(
                query: search.inputQuery,
                source: search.activeSource,
                providerSuggestions: search.suggestions
            )

            GeometryReader { proxy in
                let overlayFrame = proxy.frame(in: .global)
                panel(suggestions)
                    .offset(
                        x: searchFieldFrame.minX - overlayFrame.minX + 2,
                        y: searchFieldFrame.maxY - overlayFrame.minY + 3
                    )
            }
        }
    }

    private func panel(_ suggestions: [MusicSearchSuggestion]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(suggestions) { suggestion in
                VStack(spacing: 0) {
                    if suggestion.kind != .keyword {
                        Divider()
                            .padding(.horizontal, 8)
                    }
                    suggestionButton(suggestion)
                }
            }
        }
        .padding(6)
        .frame(width: searchFieldFrame.width * 0.8, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.quaternary)
        }
        .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
    }

    private func suggestionButton(_ suggestion: MusicSearchSuggestion) -> some View {
        Button {
            search.submitSearch(suggestion.query)
        } label: {
            SearchSuggestionRow(suggestion: suggestion)
                .padding(.horizontal, 8)
                .padding(.vertical, suggestion.kind == .keyword ? 4 : 6)
        }
        .buttonStyle(.plain)
    }
}
#endif

private enum SearchSuggestionPresentation {
    static func make(
        query: String,
        source: CatalogSource?,
        providerSuggestions: [MusicSearchSuggestion]
    ) -> [MusicSearchSuggestion] {
        guard let source, !query.isEmpty else { return [] }
        let normalizedQuery = normalize(query)
        let exactQuery = MusicSearchSuggestion(
            source: source,
            providerID: "submit:\(normalizedQuery)",
            query: query,
            detail: nil,
            kind: .keyword,
            artworkReference: nil,
            artworkSeed: nil
        )
        let provider = providerSuggestions.filter { $0.source == source }
        let keywords = MusicSearchSuggestion.limited(
            [exactQuery] + provider.filter { $0.kind == .keyword },
            to: 3
        )
        let tracks = provider.filter { $0.kind == .track }
        let albums = provider.filter { $0.kind == .album }
        let artists = provider.filter { $0.kind == .artist }
        let musicVideos = provider.filter { $0.kind == .musicVideo }
        let playlists = provider.filter { $0.kind == .playlist }

        var arranged = keywords
        arranged.append(contentsOf: tracks.prefix(3))
        arranged.append(contentsOf: albums.prefix(1))
        arranged.append(contentsOf: artists.prefix(1))
        arranged.append(contentsOf: musicVideos.prefix(1))
        arranged.append(contentsOf: tracks.dropFirst(3))
        arranged.append(contentsOf: albums.dropFirst(1))
        arranged.append(contentsOf: artists.dropFirst(1))
        arranged.append(contentsOf: musicVideos.dropFirst(1))
        arranged.append(contentsOf: playlists)
        return MusicSearchSuggestion.limited(arranged, to: 10)
    }

    private static func normalize(_ value: String) -> String {
        value
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

struct SearchSuggestionRow: View {
    let suggestion: MusicSearchSuggestion

    private var artworkWidth: CGFloat {
        suggestion.kind == .musicVideo ? 50 : 32
    }

    var body: some View {
        HStack(spacing: 10) {
            if let artworkSeed = suggestion.artworkSeed {
                ArtworkView(
                    seed: artworkSeed,
                    url: suggestion.artworkReference,
                    cornerRadius: suggestion.kind == .artist ? 18 : 5,
                    showsNote: false,
                    fallbackSystemImage: suggestion.kind.systemImage,
                    targetSize: artworkWidth
                )
                .frame(width: artworkWidth, height: 32)
            } else {
                Image(systemName: suggestion.kind.systemImage)
                    .foregroundStyle(.secondary)
                    .frame(width: artworkWidth, height: 32)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(suggestion.query)
                    .lineLimit(1)
                if suggestion.kind != .keyword {
                    if let detail = suggestion.detail, !detail.isEmpty {
                        Text("\(suggestion.kind.displayName) · \(detail)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(suggestion.kind.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(suggestion.query)
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        guard let detail = suggestion.detail, !detail.isEmpty else {
            return suggestion.kind.displayName
        }
        return "\(suggestion.kind.displayName)，\(detail)"
    }
}

private extension MusicSearchSuggestion.Kind {
    var systemImage: String {
        switch self {
        case .keyword: "magnifyingglass"
        case .track: "music.note"
        case .artist: "music.mic"
        case .album: "square.stack"
        case .musicVideo: "play.rectangle"
        case .playlist: "music.note.list"
        }
    }

    var displayName: String {
        switch self {
        case .keyword: "搜索建议"
        case .track: "歌曲"
        case .artist: "艺人"
        case .album: "专辑"
        case .musicVideo: "MV"
        case .playlist: "歌单"
        }
    }
}

struct SearchSourceSwitcher: View {
    @Binding var selection: CatalogSource?
    let sources: [CatalogSource]
    @FocusState private var focusedSource: CatalogSource?

    var body: some View {
        HStack(spacing: 3) {
            ForEach(sources) { source in
                sourceButton(source)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .fixedSize()
        .glassEffect()
        .accessibilityRepresentation {
            Picker("搜索音乐来源", selection: $selection) {
                ForEach(sources) { source in
                    Text(source.displayName)
                        .tag(source as CatalogSource?)
                }
            }
            .pickerStyle(.palette)
        }
    }

    private func sourceButton(_ source: CatalogSource) -> some View {
        let isSelected = selection == source

        return Button {
            selection = source
            focusedSource = source
        } label: {
            SearchSourceLogo(source: source, isSelected: isSelected)
                .frame(width: buttonWidth, height: buttonHeight)
                .background(
                    isSelected ? Color.primary.opacity(0.11) : .clear,
                    in: .capsule
                )
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .focusable()
        .focusEffectDisabled()
        .focused($focusedSource, equals: source)
        .onKeyPress(
            keys: [.leftArrow, .upArrow, .rightArrow, .downArrow]
        ) { press in
            switch press.key {
            case .leftArrow, .upArrow:
                moveSelection(from: source, offset: -1)
            case .rightArrow, .downArrow:
                moveSelection(from: source, offset: 1)
            default:
                return .ignored
            }
            return .handled
        }
        .help("使用\(source.displayName)搜索")
        .accessibilityLabel(source.displayName)
        .accessibilityValue(isSelected ? "已选择" : "未选择")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var buttonWidth: CGFloat {
#if os(macOS)
        32
#else
        44
#endif
    }

    private var buttonHeight: CGFloat {
#if os(macOS)
        28
#else
        44
#endif
    }

    private func moveSelection(from source: CatalogSource, offset: Int) {
        guard let index = sources.firstIndex(of: source), !sources.isEmpty else { return }
        let nextIndex = (index + offset + sources.count) % sources.count
        let nextSource = sources[nextIndex]
        selection = nextSource
        focusedSource = nextSource
    }
}

private enum SearchSourceBrand {
    static let neteaseRed = Color(red: 0.91, green: 0.06, blue: 0.10)
}

private struct SearchSourceLogo: View {
    let source: CatalogSource
    let isSelected: Bool

    private let logoSize: CGFloat = 17

    var body: some View {
        Group {
            switch source {
            case .netease:
                Image("NeteaseMusicLogo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(
                        isSelected
                            ? SearchSourceBrand.neteaseRed
                            : Color.secondary.opacity(0.72)
                    )
                    .frame(width: logoSize, height: logoSize)
            case .qq:
                Image("QQMusicLogo")
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .saturation(isSelected ? 1 : 0)
                    .brightness(isSelected ? 0 : -0.18)
                    .opacity(isSelected ? 1 : 0.62)
                    .frame(width: logoSize, height: logoSize)
            case .joox:
                Image("JooxMusicLogo")
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .saturation(isSelected ? 1 : 0)
                    .brightness(isSelected ? 0 : -0.18)
                    .opacity(isSelected ? 1 : 0.62)
                    .frame(width: logoSize, height: logoSize)
            case .mock, .spotify:
                Image(systemName: source.systemImage)
                    .font(.system(size: logoSize, weight: .semibold))
                    .foregroundStyle(
                        isSelected ? Color.primary : Color.secondary.opacity(0.72)
                    )
                    .frame(width: logoSize, height: logoSize)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct SourceSearchPrompt: View {
    let source: CatalogSource

    var body: some View {
        ContentUnavailableView(
            "搜索\(source.displayName)",
            systemImage: source.systemImage,
            description: Text("输入歌曲、艺人或歌词关键词，选择提示或按回车开始搜索")
        )
    }
}
