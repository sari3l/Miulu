import SwiftUI
import SwiftData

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

    var body: some View {
        Group {
#if os(macOS)
            macRoot
                .frame(minWidth: 980, minHeight: 550)
#else
            iosTabShell
#endif
        }
        .tint(.pink)
        .task {
            MockCatalog.seedIfNeeded(in: modelContext)
            do {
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

#if os(macOS)
    private var splitShell: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
                .navigationSplitViewColumnWidth(200)
        } detail: {
            NavigationStack(path: $macPath) {
                detailRoot
                    .withMusicDestinations()
            }
            .toolbar {
                if showsSearchToolbar {
                    ToolbarItem(placement: .principal) {
                        SearchToolbarControls(search: search)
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
            .overlay(alignment: .bottom) {
                MacMiniPlayerView()
            }
        }

        .onChange(of: selection) {
            if !macPath.isEmpty {
                macPath.removeAll()
            }
        }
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
#endif

    private var showsSearchToolbar: Bool {
        guard macPath.isEmpty else { return false }
        switch selection ?? .home {
        case .home, .search:
            return true
        default:
            return false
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
            context: modelContext
        )
    }

    private func presentCollectionError(_ error: Error) {
        collectionErrorMessage = error.localizedDescription
        isShowingCollectionError = true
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
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var isCreatingPlaylist = false
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        List(selection: $selection) {
            Label("搜索", systemImage: "magnifyingglass")
                .tag(SidebarItem.search)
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

            if !systemPlaylists.isEmpty {
                Section("系统列表") {
                    ForEach(systemPlaylists) { playlist in
                        Label(playlist.name, systemImage: systemImage(for: playlist))
                            .tag(SidebarItem.playlist(playlist.localID))
                    }
                }
            }

            Section {
                Label("所有播放列表", systemImage: "square.grid.2x2")
                    .tag(SidebarItem.playlists)
                ForEach(localPlaylists) { playlist in
                    Label(playlist.name, systemImage: "music.note.list")
                        .tag(SidebarItem.playlist(playlist.localID))
                        .contextMenu {
                            if canDelete(playlist) {
                                Button("删除播放列表", systemImage: "trash", role: .destructive) {
                                    delete(playlist)
                                }
                            }
                        }
                }
            } header: {
                HStack {
                    Text("本地播放列表")
                    Spacer()
                    Button {
                        isCreatingPlaylist = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("新建本地播放列表")
                }
            }

            ForEach(accountSources, id: \.self) { source in
                AccountPlaylistSidebarSection(
                    source: source,
                    playlists: accountPlaylists(for: source)
                )
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountFooter()
        }
        .sheet(isPresented: $isCreatingPlaylist) {
            CreateLocalPlaylistSheet { playlist in
                selection = .playlist(playlist.localID)
            }
        }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var systemPlaylists: [Playlist] {
        playlists
            .filter(\.isSystemCollection)
            .sorted { lhs, rhs in
                if lhs.kind == rhs.kind { return lhs.name < rhs.name }
                return lhs.kind == .favorites
            }
    }

    private var localPlaylists: [Playlist] {
        playlists.filter {
            $0.ownership == .local
                && $0.kind == .playlist
                && !$0.isSystemCollection
                && $0.isEditable
        }
    }

    private var accountSources: [CatalogSource] {
        let present = Set(playlists.lazy.filter { $0.ownership == .account }.map(\.source))
        return accounts.loggedInSources.filter(present.contains)
    }

    private func accountPlaylists(for source: CatalogSource) -> [Playlist] {
        playlists.filter { $0.ownership == .account && $0.source == source }
    }

    private func systemImage(for playlist: Playlist) -> String {
        switch playlist.kind {
        case .favorites: "star.fill"
        case .recentlyPlayed: "clock.arrow.circlepath"
        default: "music.note.list"
        }
    }

    private func canDelete(_ playlist: Playlist) -> Bool {
        playlist.ownership == .local
            && playlist.kind == .playlist
            && !playlist.isSystemCollection
            && playlist.isEditable
    }

    private func delete(_ playlist: Playlist) {
        do {
            let wasSelected = selection == .playlist(playlist.localID)
            try library.deleteLocalPlaylist(playlist, in: modelContext)
            if wasSelected { selection = .playlists }
        } catch {
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}

private struct AccountPlaylistSidebarSection: View {
    let source: CatalogSource
    let playlists: [Playlist]
    @State private var isExpanded = true

    var body: some View {
        Section("\(source.displayName)账号", isExpanded: $isExpanded) {
            ForEach(playlists) { playlist in
                HStack(spacing: 8) {
                    ArtworkView(
                        seed: playlist.coverSeed,
                        url: playlist.pictureID,
                        cornerRadius: 4,
                        showsNote: false,
                        fallbackSystemImage: "music.note",
                        targetSize: 18
                    )
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)

                    Text(playlist.name)
                        .lineLimit(1)
                }
                .tag(SidebarItem.playlist(playlist.localID))
                .accessibilityLabel("\(playlist.name)，来源\(source.displayName)")
            }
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
                        CachedRemoteImage(url: url, targetSize: 28) {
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
