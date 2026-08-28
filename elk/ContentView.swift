import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @State private var selection: SidebarItem? = .home
    @State private var path: [Route] = []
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
#if os(macOS)
        .background(WindowTitleLineHider())
#endif
        .task {
            MockCatalog.seedIfNeeded(in: modelContext)
            player.restore(from: modelContext)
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
            case .compact:
                MacCompactNowPlayingView()
                    .frame(minWidth: 300, maxWidth: 420, minHeight: 340, maxHeight: 480)
            case .nowPlaying:
                MacNowPlayingView()
                    .frame(minWidth: 980, minHeight: 600)
                    .tint(.primary)
                    .toolbar(.automatic, for: .windowToolbar)
                    .toolbar {
                        NowPlayingToolbarItems()
                    }
            case .library:
                splitShell
                    .frame(minWidth: 980, minHeight: 600)
                    .tint(.pink)
                    .toolbar(.automatic, for: .windowToolbar)
            }
        }
        .onChange(of: player.macChrome) { _, chrome in
            MacWindowChrome.apply(chrome)
        }
        .onAppear {
            MacWindowChrome.apply(player.macChrome)
        }
    }
#endif

    private var splitShell: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
                .navigationSplitViewColumnWidth(200)
        } detail: {
            NavigationStack(path: $path) {
                detailRoot
                    .withMusicDestinations()
            }
            .toolbar {
                DefaultToolbarItem(kind: .sidebarToggle, placement: .navigation)
                ToolbarSpacer(.flexible)
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("搜索", text: Bindable(search).text)
                            .textFieldStyle(.plain)
                    }
                    .padding(.horizontal, 9)
                    .frame(width: 220, height: 28)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.trailing, inspectorToolbarReservation)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .overlay(alignment: .bottom) {
                MacMiniPlayerView()
            }
        }
        .inspector(isPresented: inspectorPresented) {
            Group {
                switch player.inspector {
                case .lyrics:
                    LyricsInspectorView()
                case .queue:
                    QueueInspectorView()
                case .hidden:
                    EmptyView()
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: selection) { _, _ in
            path = []
        }
    }

    private var inspectorToolbarReservation: CGFloat {
        guard !player.showNowPlaying else { return 0 }
        switch player.inspector {
        case .hidden:
            return 0
        case .lyrics:
            return 320
        case .queue:
            return 320
        }
    }

    private var inspectorPresented: Binding<Bool> {
        Binding(
            get: { player.inspector != .hidden && !player.showNowPlaying },
            set: { presented in
                if !presented { player.inspector = .hidden }
            }
        )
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
    private var accountName: String {
#if os(macOS)
        NSUserName()
#else
        "未登录"
#endif
    }

    private var initial: String {
        String(accountName.prefix(1)).uppercased()
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.secondary.opacity(0.22))
                .frame(width: 28, height: 28)
                .overlay {
                    Text(initial)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            Text(accountName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

#Preview {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    let container = try! ModelContainer(
        for: Artist.self, Album.self, Track.self, Playlist.self, PlaylistEntry.self, PlayEvent.self, Genre.self,
        configurations: configuration
    )
    MockCatalog.seedIfNeeded(in: container.mainContext)
    return ContentView()
        .modelContainer(container)
        .environment(PlayerController())
        .environment(SearchState())
}
