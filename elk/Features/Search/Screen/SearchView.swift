import SwiftUI

struct SearchView: View {
    @Environment(SearchState.self) private var search

    var body: some View {
        @Bindable var search = search

        Group {
            if let source = search.activeSource {
                if query.isEmpty {
                    CenteredContentState {
                        SourceSearchPrompt(source: source)
                    }
                } else {
                    ScrollView {
                        SearchResultsContent(
                            query: query,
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
            description: Text("在搜索框中输入歌曲、艺人或歌词关键词")
        )
    }
}
