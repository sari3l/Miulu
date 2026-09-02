import SwiftUI
import SwiftData

#if os(macOS)
private enum MacLibraryLayout {
    static let sidebarWidth: CGFloat = 200
    static let inspectorWidth: CGFloat = 260
    static let minimumWindowWidth: CGFloat = 980
    static let minimumWindowHeight: CGFloat = 550
    static let miniPlayerBottomInset: CGFloat = 12
}
#endif

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(LibraryCollectionStore.self) private var library
    @State private var selection: SidebarItem? = .home
    @State private var tab: AppTab = .browse
    @State private var homePath: [Route] = []
    @State private var browsePath: [Route] = []
    @State private var radioPath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var searchPath: [Route] = []
    @State private var macPath: [Route] = []
    @State private var collectionErrorMessage = ""
    @State private var isShowingCollectionError = false
    @State private var trackRowHoverState = TrackRowHoverState()

    var body: some View {
        Group {
#if os(macOS)
            macRoot
#else
            iosTabShell
#endif
        }
        .environment(trackRowHoverState)
        .task {
            do {
                try LegacyMockCatalogCleanup.run(in: modelContext)
                try library.bootstrap(in: modelContext)
                player.restore(from: modelContext)
                await accounts.bootstrap()
                try await syncAccountPlaylists()
            } catch {
                presentCollectionError(error)
            }
        }
        .task(id: accounts.activeAccounts) {
            guard accounts.hasBootstrapped else { return }
            do {
                try await syncAccountPlaylists()
            } catch {
                presentCollectionError(error)
            }
        }
        .sheet(item: Bindable(accounts).pendingLoginSource) { source in
            MusicLoginSheet(source: source)
        }
#if os(iOS)
        .sheet(isPresented: Bindable(player).showNowPlaying) {
            NowPlayingView()
        }
#endif
        .alert("资料库同步失败", isPresented: $isShowingCollectionError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(collectionErrorMessage)
        }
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
            if player.showNowPlaying {
                MacNowPlayingView()
                    .tint(.primary)
                    .environment(\.colorScheme, .dark)
                    .toolbar {
                        NowPlayingNavigationToolbarItems()
                        ToolbarSpacer(.flexible)
                        NowPlayingPrimaryActionToolbarItems()
                    }
                    .ignoresSafeArea(.container, edges: .top)
            } else {
                splitShell
            }
        }
        .frame(
            minWidth: MacLibraryLayout.minimumWindowWidth,
            minHeight: MacLibraryLayout.minimumWindowHeight
        )
    }

    private var macInspectorPresentation: Binding<Bool> {
        Binding(
            get: {
                player.isInspectorPresented && !player.showNowPlaying
            },
            set: { isPresented in
                guard !player.showNowPlaying else { return }
                player.isInspectorPresented = isPresented
            }
        )
    }

#endif

#if os(macOS)
    private var splitShell: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
                .navigationSplitViewColumnWidth(MacLibraryLayout.sidebarWidth)
        } detail: {
            NavigationStack(path: $macPath) {
                detailRoot
                    .withMusicDestinations()
            }
            .toolbar {
                if showsSearchToolbar {
                    ToolbarItem(placement: .principal) {
                        ToolbarSearchField(
                            text: Bindable(search).text,
                            prompt: "搜索",
                            onSubmit: search.retryRemoteResults
                        )
                    }
                    .sharedBackgroundVisibility(.hidden)

                    if search.showsSourceSwitcher {
                        ToolbarItem(placement: .primaryAction) {
                            SearchSourceSwitcher(
                                selection: Bindable(search).selectedSource,
                                sources: search.availableSources
                            )
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MacMiniPlayerView()
                    .frame(minWidth: 250, maxWidth: 750)
                    .padding(.bottom, MacLibraryLayout.miniPlayerBottomInset)
            }
        }
        .onChange(of: selection) {
            if !macPath.isEmpty {
                macPath.removeAll()
            }
        }
        .inspector(isPresented: macInspectorPresentation) {
            Group {
                switch player.inspector {
                case .lyrics:
                    LyricsInspectorView()
                case .queue:
                    QueueInspectorView()
                }
            }
            .inspectorColumnWidth(MacLibraryLayout.inspectorWidth)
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
#endif

    private var showsSearchToolbar: Bool {
        !player.showNowPlaying && macPath.isEmpty && selection == .search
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
        .onSubmit(of: .search) {
            search.retryRemoteResults()
        }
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
        case .playlist(let localID):
            PlaylistDetailView(
                localID: localID,
                onPlaylistDeleted: {
                    selection = .playlists
                }
            )
        }
    }

    private func syncAccountPlaylists() async throws {
        try await library.syncAccountPlaylists(
            accounts: accounts.activeAccounts,
            context: modelContext,
            forceRefresh: false
        )
    }

    private func presentCollectionError(_ error: Error) {
        collectionErrorMessage = error.localizedDescription
        isShowingCollectionError = true
    }
}
