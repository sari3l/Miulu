import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(MusicAccountStore.self) private var accounts
    @State private var selection: SidebarItem? = .home
    @State private var tab: AppTab = .browse
    @State private var homePath: [Route] = []
    @State private var browsePath: [Route] = []
    @State private var radioPath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var searchPath: [Route] = []

    var body: some View {
        Group {
#if os(macOS)
            macRoot
#else
            iosTabShell
#endif
        }
        .tint(.pink)
        .task {
            MockCatalog.seedIfNeeded(in: modelContext)
            player.restore(from: modelContext)
            await accounts.bootstrap()
        }
        .sheet(item: Bindable(accounts).pendingLoginSource) { source in
            MusicLoginSheet(source: source)
        }
#if os(iOS)
        .sheet(isPresented: Bindable(player).showNowPlaying) {
            NowPlayingView()
        }
#endif
        .onChange(of: search.text) { _, newValue in
            if !newValue.isEmpty {
                selection = .search
                tab = .search
            }
        }
    }

#if os(macOS)
    private var macRoot: some View {
        Group {
            switch player.macChrome {
            case .nowPlaying:
                MacNowPlayingView()
                    .tint(.primary)
                    .toolbar {
                        NowPlayingToolbarItems()
                    }
            case .library:
                splitShell
                    .tint(.pink)
            }
        }
    }
#endif

    private var splitShell: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
                .navigationSplitViewColumnWidth(200)
        } detail: {
            NavigationStack {
                detailRoot
                    .withMusicDestinations()
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    SearchToolbarControls(search: search)
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarItem(placement: .primaryAction) {
                    if search.showsSourceSwitcher {
                        SearchSourceSwitcher(
                            selection: Bindable(search).selectedSource,
                            sources: search.availableSources
                        )
                    }
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .overlay(alignment: .bottom) {
                MacMiniPlayerView()
            }
        }
        .frame(minWidth: 975, minHeight: 550)
        .inspector(isPresented: Bindable(player).isInspectorPresented) {
            Group {
                switch player.inspector {
                case .lyrics:
                    LyricsInspectorView()
                case .queue:
                    QueueInspectorView()
                }
            }
            .inspectorColumnWidth(300)
            .ignoresSafeArea()
            .toolbar {
                // BUG 必须要这么做，否则detailview的toolbar会入侵
                ToolbarItem {
                    Text("")
                }
            }
            .toolbarItemHidden()
        }
    }

#if !os(macOS)
    private var iosTabShell: some View {
        TabView(selection: $tab) {
            Tab("主页", systemImage: "house.fill", value: AppTab.home) {
                NavigationStack(path: $homePath) {
                    HomeView()
                        .withMusicDestinations()
                }
            }
            Tab("新发现", systemImage: "square.grid.2x2.fill", value: AppTab.browse) {
                NavigationStack(path: $browsePath) {
                    BrowseView()
                        .withMusicDestinations()
                }
            }
            Tab("电台", systemImage: "dot.radiowaves.left.and.right", value: AppTab.radio) {
                NavigationStack(path: $radioPath) {
                    RadioView()
                        .withMusicDestinations()
                }
            }
            Tab("资料库", systemImage: "play.square.stack.fill", value: AppTab.library) {
                NavigationStack(path: $libraryPath) {
                    LibraryHomeView()
                        .withMusicDestinations()
                }
            }
            Tab("搜索", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                NavigationStack(path: $searchPath) {
                    SearchView()
                        .withMusicDestinations()
                }
            }
        }
        .searchable(text: Bindable(search).text, prompt: "歌曲、艺人、歌词")
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerView()
        }
        .tabViewStyle(.sidebarAdaptable)
    }
#endif

    @ViewBuilder
    private var detailRoot: some View {
        switch selection ?? .home {
        case .search:
            SearchView()
        case .home:
            HomeView()
        case .radio:
            RadioView()
        case .recentlyAdded:
            RecentlyAddedView()
        case .artists:
            ArtistsView()
        case .albums:
            AlbumsView()
        case .songs:
            SongsView()
        case .playlists:
            PlaylistsView()
        case .playlist(let key):
            PlaylistDetailView(sourceKey: key)
        }
    }
}

private struct SearchToolbarControls: View {
    @Bindable var search: SearchState

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("搜索", text: $search.text)
                .textFieldStyle(.plain)
        }
        .padding(.horizontal, 9)
        .frame(width: 220, height: 28)
        .background(.regularMaterial, in: Capsule())
    }
}

struct SidebarView: View {
    @Binding var selection: SidebarItem?
    @Query(sort: \Playlist.title) private var playlists: [Playlist]

    var body: some View {
        List(selection: $selection) {
            Label("主页", systemImage: "house")
                .tag(SidebarItem.home)
            Label("电台", systemImage: "dot.radiowaves.left.and.right")
                .tag(SidebarItem.radio)

            Section("资料库") {
                Label("最近添加", systemImage: "clock")
                    .tag(SidebarItem.recentlyAdded)
                Label("艺人", systemImage: "music.mic")
                    .tag(SidebarItem.artists)
                Label("专辑", systemImage: "square.stack")
                    .tag(SidebarItem.albums)
                Label("歌曲", systemImage: "music.note")
                    .tag(SidebarItem.songs)
            }

            Section("播放列表") {
                Label("所有播放列表", systemImage: "square.grid.2x2")
                    .tag(SidebarItem.playlists)
                ForEach(playlists.filter { $0.kind != .radio && $0.isInLibrary }) { playlist in
                    Label(playlist.title, systemImage: "music.note.list")
                        .tag(SidebarItem.playlist(playlist.sourceKey))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountFooter()
        }
    }
}

struct AccountFooter: View {
    @Environment(MusicAccountStore.self) private var accounts
    @State private var isShowingAccounts = false

    private var accountName: String {
        accounts.primaryAccount?.nickname ?? "音乐账号"
    }

    private var initial: String {
        String(accountName.prefix(1)).uppercased()
    }

    var body: some View {
        Button {
            isShowingAccounts.toggle()
        } label: {
            HStack(spacing: 10) {
                Group {
                    if let avatar = accounts.primaryAccount?.avatarURL,
                       let url = URL(string: avatar) {
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            accountPlaceholder
                        }
                    } else {
                        accountPlaceholder
                    }
                }
                .frame(width: 28, height: 28)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 1) {
                    Text(accountName)
                        .font(.subheadline)
                        .lineLimit(1)
                    Text(accounts.loggedInSources.isEmpty ? "登录音乐服务" : "管理音乐服务")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
        .popover(isPresented: $isShowingAccounts, arrowEdge: .trailing) {
            MusicAccountsPopover()
        }
    }

    private var accountPlaceholder: some View {
        Circle()
            .fill(Color.secondary.opacity(0.22))
            .overlay {
                Text(initial)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
    }
}

#Preview {
    let registry = MusicSourceRegistry(
        netease: PreviewMusicSourceService(source: .netease),
        qq: PreviewMusicSourceService(source: .qq),
        joox: PreviewCatalogSourceService(source: .joox)
    )
    let catalog = MusicCatalogService(registry: registry)
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    let container = try! ModelContainer(
        for: Artist.self, Album.self, Track.self, Playlist.self, PlaylistEntry.self, PlayEvent.self, Genre.self,
        configurations: configuration
    )
    MockCatalog.seedIfNeeded(in: container.mainContext)
    return ContentView()
        .modelContainer(container)
        .environment(PlayerController(catalog: catalog))
        .environment(MusicAccountStore(registry: registry))
        .environment(SearchState(catalog: catalog))
}

nonisolated private struct PreviewCatalogSourceService: MusicCatalogSourceService {
    let source: CatalogSource

    func search(_ query: String, limit: Int) async throws -> [CatalogSearchTrack] { [] }
}

nonisolated private struct PreviewMusicSourceService: MusicSourceService {
    let source: CatalogSource
    var supportedLoginMethods: [MusicLoginMethod] {
        source == .qq ? [.wechat, .qq] : [.serviceApp]
    }

    func restoreAccount() async -> MusicSourceAccount? { nil }

    func beginQRCodeLogin(method: MusicLoginMethod) async throws -> MusicLoginTicket {
        throw MusicServiceError.sourceUnavailable
    }

    func pollQRCodeLogin(_ ticket: MusicLoginTicket) async throws -> MusicLoginState {
        throw MusicServiceError.sourceUnavailable
    }

    func logout() async {}

    func search(_ query: String, limit: Int) async throws -> [CatalogSearchTrack] { [] }

    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL {
        throw MusicServiceError.streamUnavailable
    }
}
