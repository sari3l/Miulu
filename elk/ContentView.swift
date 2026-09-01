import SwiftUI
import SwiftData

#if os(macOS)
private enum MacLibraryLayout {
    static let sidebarWidth: CGFloat = 200
    static let inspectorWidth: CGFloat = 260
    static let minimumWindowWidth: CGFloat = 980
    static let minimumWindowHeight: CGFloat = 550
    static let miniPlayerContentSpacing: CGFloat = 8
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

    var body: some View {
        Group {
#if os(macOS)
            macRoot
#else
            iosTabShell
#endif
        }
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
            VStack(spacing: MacLibraryLayout.miniPlayerContentSpacing) {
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

                MacMiniPlayerView()
                    .frame(minWidth: 250, maxWidth: 750)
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

private struct SearchToolbarControls: View {
    @Bindable var search: SearchState

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("搜索", text: $search.text)
                .textFieldStyle(.plain)
                .onSubmit {
                    search.retryRemoteResults()
                }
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
    @State private var arePlaylistsExpanded = true
    @State private var isPlaylistHeaderHovering = false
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
                if let recentlyPlayedPlaylist {
                    Label(recentlyPlayedPlaylist.name, systemImage: "clock.arrow.circlepath")
                        .tag(SidebarItem.playlist(recentlyPlayedPlaylist.localID))
                }
                Label("最近添加", systemImage: "clock")
                    .tag(SidebarItem.recentlyAdded)
                Label("艺人", systemImage: "music.mic")
                    .tag(SidebarItem.artists)
                Label("专辑", systemImage: "square.stack")
                    .tag(SidebarItem.albums)
                Label("歌曲", systemImage: "music.note")
                    .tag(SidebarItem.songs)
            }

            Section {
                if arePlaylistsExpanded {
                    Label("所有播放列表", systemImage: "square.grid.2x2")
                        .tag(SidebarItem.playlists)
                        .transition(SidebarDisclosureMotion.itemTransition)

                    if let favoritesPlaylist {
                        Label(favoritesPlaylist.name, systemImage: "star.fill")
                            .tag(SidebarItem.playlist(favoritesPlaylist.localID))
                            .transition(SidebarDisclosureMotion.itemTransition)
                    }

                    ForEach(localPlaylists) { playlist in
                        Label(playlist.name, systemImage: "music.note.list")
                            .tag(SidebarItem.playlist(playlist.localID))
                            .transition(SidebarDisclosureMotion.itemTransition)
                            .contextMenu {
                                if canDelete(playlist) {
                                    Button("删除播放列表", systemImage: "trash", role: .destructive) {
                                        delete(playlist)
                                    }
                                }
                            }
                    }
                }
            } header: {
                Button {
                    withAnimation(SidebarDisclosureMotion.animation) {
                        arePlaylistsExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("播放列表")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(
                                .degrees(arePlaylistsExpanded ? 90 : 0)
                            )
                            .opacity(isPlaylistHeaderHovering ? 1 : 0)
                            .scaleEffect(isPlaylistHeaderHovering ? 1 : 0.88)
                            .accessibilityHidden(true)
                            .padding(.trailing, 10)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .onHover { hovering in
                    isPlaylistHeaderHovering = hovering
                }
                .animation(
                    .easeInOut(duration: 0.18),
                    value: isPlaylistHeaderHovering
                )
                .accessibilityLabel("播放列表")
                .accessibilityValue(arePlaylistsExpanded ? "已展开" : "已折叠")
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
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var recentlyPlayedPlaylist: Playlist? {
        systemPlaylist(kind: .recentlyPlayed)
    }

    private var favoritesPlaylist: Playlist? {
        systemPlaylist(kind: .favorites)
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

    private func systemPlaylist(kind: PlaylistKind) -> Playlist? {
        playlists
            .filter {
                $0.ownership == .local
                    && $0.source == .mock
                    && $0.kind == kind
            }
            .min { $0.createdAt < $1.createdAt }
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
    @State private var isHeaderHovering = false

    var body: some View {
        Section {
            if isExpanded {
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
                    .transition(SidebarDisclosureMotion.itemTransition)
                    .accessibilityLabel("\(playlist.name)，来源\(source.displayName)")
                }
            }
        } header: {
            Button {
                withAnimation(SidebarDisclosureMotion.animation) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(source.displayName)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .opacity(isHeaderHovering ? 1 : 0)
                        .scaleEffect(isHeaderHovering ? 1 : 0.88)
                        .accessibilityHidden(true)
                        .padding(.trailing, 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .onHover { hovering in
                isHeaderHovering = hovering
            }
            .animation(.easeInOut(duration: 0.18), value: isHeaderHovering)
            .accessibilityLabel("\(source.displayName)账号播放列表")
            .accessibilityValue(isExpanded ? "已展开" : "已折叠")
        }
    }
}

private enum SidebarDisclosureMotion {
    static let animation = Animation.easeInOut(duration: 0.2)
    static let itemTransition = AnyTransition.asymmetric(
        insertion: .move(edge: .top).combined(with: .opacity),
        removal: .move(edge: .top).combined(with: .opacity)
    )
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
