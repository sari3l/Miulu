import SwiftUI
import SwiftData

#if os(macOS)
private enum MacLibraryLayout {
    static let sidebarWidth: CGFloat = 210
    static let inspectorWidth: CGFloat = 260
    static let miniPlayerBottomInset: CGFloat = 12
    static let miniPlayerContentSpacing: CGFloat = 12
}
#endif

struct ContentView: View {
    var startupURL: URL? = nil
    @Environment(\.modelContext) private var modelContext
    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme
    @State private var selection: SidebarItem? = .home
    @State private var tab: AppTab = .home
    @State private var homePath: [Route] = []
    @State private var browsePath: [Route] = []
    @State private var radioPath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var searchPath: [Route] = []
    @State private var macPath: [Route] = []
    @State private var collectionErrorMessage = ""
    @State private var isShowingCollectionError = false
    @State private var trackRowHoverState = TrackRowHoverState()
    @State private var radioContent = RadioContentStore()
#if os(iOS)
    @State private var widgetPlaybackTask: Task<Void, Never>?
    @State private var widgetPlaybackError: String?
    @State private var widgetNavigationIntent = UUID()
#endif
#if os(macOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPlaybackLayerVisible = false
    @State private var isPlaybackToolbarCovered = false
    @State private var playbackPresentationRevision = 0
    @State private var macMiniPlayerHeight: CGFloat = 0
    @State private var macColumnVisibility: NavigationSplitViewVisibility = .all
#endif

    var body: some View {
        Group {
#if os(macOS)
            macRoot
#elseif os(iOS)
            IOSPlayerHost(onNavigate: navigateFromPlayer) {
                IOSMusicShelfHost {
                    iosTabShell
                }
            }
#else
            iosTabShell
#endif
        }
        .environment(trackRowHoverState)
        .environment(radioContent)
        .musicPlaylistAdditionFeedback()
        .task {
            do {
#if os(iOS)
                try await CarPlayServices.shared?.bootstrap()
#else
                await accounts.bootstrap()
                try await syncAccountPlaylists()
#endif
            } catch {
                presentCollectionError(error)
            }
        }
        .task(id: accounts.playlistSynchronizationIdentity) {
            guard accounts.hasBootstrapped else { return }
            do {
                try await syncAccountPlaylists()
            } catch {
                presentCollectionError(error)
            }
        }
        .musicAccountPresentation(item: Bindable(accounts).pendingLoginSource) { source in
            MusicLoginSheet(source: source)
        }
        .alert("资料库同步失败", isPresented: $isShowingCollectionError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(collectionErrorMessage)
        }
        .onReceive(NotificationCenter.default.publisher(for: .musicNavigate)) { notification in
            guard let request = notification.object as? MusicNavigationRequest else { return }
            player.showNowPlaying = false
#if os(iOS)
            navigateFromPlayer(to: request.route)
#else
            macPath.append(request.route)
#endif
        }
        .onOpenURL { url in openSharedContent(url) }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            if let url = activity.webpageURL { openSharedContent(url) }
        }
        .task(id: startupURL) {
            if let startupURL { openSharedContent(startupURL) }
        }
        .onChange(of: search.text) { _, newValue in
            if !newValue.isEmpty {
#if os(iOS)
                invalidateWidgetNavigation()
#endif
                selection = .search
                tab = .search
            }
        }
#if os(iOS)
        .task {
            if let startupURL { handleSystemURL(startupURL) }
        }
        .onOpenURL { url in
            handleSystemURL(url)
        }
        .alert("无法播放小组件内容", isPresented: Binding(
            get: { widgetPlaybackError != nil }, set: { if !$0 { widgetPlaybackError = nil } }
        )) {
            Button("好", role: .cancel) { widgetPlaybackError = nil }
        } message: {
            Text(widgetPlaybackError ?? "")
        }
#endif
    }

    private func openSharedContent(_ url: URL) {
        guard let link = MusicContentLink(url: url) else { return }
        if link.playsOnOpen, let track = link.sharedTrack {
#if os(iOS)
            invalidateWidgetNavigation()
#endif
            player.playCatalog(track, in: [track], context: modelContext) {
                player.nowPlayingPanel = nil
                player.presentNowPlaying()
            }
            return
        }
        player.showNowPlaying = false
#if os(iOS)
        invalidateWidgetNavigation()
        tab = .home
        homePath = [link.route]
#else
        selection = .home
        macPath = [link.route]
#endif
    }

#if os(iOS)
    private func handleSystemURL(_ url: URL) {
        if MusicContentLink(url: url) != nil { return }
        if url.scheme == "miulu", url.host == "now-playing" {
            invalidateWidgetNavigation()
            if player.currentTrack != nil { player.presentNowPlaying() }
            return
        }
        guard let route = MiuluWidgetRoute(url: url) else { return }
        widgetPlaybackTask?.cancel()
        widgetNavigationIntent = UUID()
        let navigationIntent = widgetNavigationIntent
        switch route {
        case .open(let page):
            switch page {
            case .home:
                tab = .home
                homePath = []
            case .recent:
                tab = .home
                widgetPlaybackTask = Task { @MainActor in
                    let recent = try? await library.recentPlaylist(in: modelContext)
                    guard !Task.isCancelled, widgetNavigationIntent == navigationIntent else { return }
                    homePath = recent.map { [.playlist($0.localID)] } ?? []
                }
            case .lyrics:
                if player.currentTrack != nil {
                    player.nowPlayingPanel = .lyrics
                    player.presentNowPlaying()
                } else {
                    tab = .home
                    homePath = []
                }
            }
        case .play(let itemID):
            let playbackIntent = player.beginPlaybackIntent()
            widgetPlaybackTask = Task { @MainActor in
                do {
                    // Explicit widget playback is the only launch path that
                    // selects audio. A normal cold launch leaves the bar empty.
                    try await CarPlayServices.shared?.prepareLocalLibrary()
                    try await player.playWidget(itemID: itemID, context: modelContext, playbackIntent: playbackIntent)
                } catch is CancellationError {
                    return
                } catch {
                    guard player.isCurrentPlaybackIntent(playbackIntent), !Task.isCancelled else { return }
                    widgetPlaybackError = error.localizedDescription
                }
            }
        }
    }

    private func navigateFromPlayer(to route: Route) {
        invalidateWidgetNavigation()
        switch tab {
        case .home: homePath.append(route)
        case .browse: browsePath.append(route)
        case .radio: radioPath.append(route)
        case .library: libraryPath.append(route)
        case .search: searchPath.append(route)
        }
    }

    private func invalidateWidgetNavigation() {
        widgetNavigationIntent = UUID()
    }

    // Only user/navigation-system writes pass through these bindings. A widget
    // completion cannot steal navigation after a tab change or another push.
    private var navigationTab: Binding<AppTab> {
        Binding(get: { tab }, set: { value in
            if value != tab { invalidateWidgetNavigation() }
            tab = value
        })
    }

    private func navigationPath(_ path: Binding<[Route]>) -> Binding<[Route]> {
        Binding(get: { path.wrappedValue }, set: { value in
            if value != path.wrappedValue { invalidateWidgetNavigation() }
            path.wrappedValue = value
        })
    }
#endif

#if os(macOS)
    private var macRoot: some View {
        // Keep the navigation hierarchy mounted while the player covers it.
        // Switching between conditional roots discarded scroll and view state.
        macLibraryShell
            .accessibilityHidden(player.showNowPlaying)
            .overlay {
                GeometryReader { geometry in
                    // Disabling hit testing on NavigationSplitView also removes
                    // its titlebar safe area on macOS. Intercept input above it
                    // instead, keeping the covered page's layout unchanged.
                    if player.showNowPlaying || isPlaybackLayerVisible {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture {}
                            .accessibilityHidden(true)
                    }
                    if isPlaybackLayerVisible {
                        MacNowPlayingView()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .tint(.primary)
                            .environment(\.colorScheme, .dark)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    }
                }
                .ignoresSafeArea(.container, edges: .top)
            }
            .background {
                PlaybackToolbarVisibility(isCovered: isPlaybackToolbarCovered)
                    .frame(width: 0, height: 0)
            }
            .onChange(of: player.showNowPlaying, initial: true) { _, isPresented in
                // Restore page controls before uncovering them; hide them only
                // after the incoming layer has covered the entire titlebar.
                playbackPresentationRevision += 1
                let revision = playbackPresentationRevision
                if !isPresented { isPlaybackToolbarCovered = false }
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.38)) {
                    isPlaybackLayerVisible = isPresented
                } completion: {
                    if playbackPresentationRevision == revision, player.showNowPlaying == isPresented {
                        isPlaybackToolbarCovered = isPresented
                    }
                }
            }
    }

    private var macLibraryShell: some View {
        splitShell
            .environment(
                \.playbackBarBottomClearance,
                macMiniPlayerHeight + MacLibraryLayout.miniPlayerBottomInset + MacLibraryLayout.miniPlayerContentSpacing
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                HStack(spacing: 0) {
                    if macColumnVisibility != .detailOnly {
                        Color.clear
                            .frame(width: MacLibraryLayout.sidebarWidth)
                            .allowsHitTesting(false)
                    }
                    MacMiniPlayerView()
                        .frame(maxWidth: .infinity)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            guard abs(height - macMiniPlayerHeight) >= 1 else { return }
                            macMiniPlayerHeight = height
                        }
                    if player.isInspectorPresented {
                        Color.clear
                            .frame(width: MacLibraryLayout.inspectorWidth)
                            .allowsHitTesting(false)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, MacLibraryLayout.miniPlayerBottomInset)
            }
    }

#endif

#if os(macOS)
    private var splitShell: some View {
        NavigationSplitView(columnVisibility: $macColumnVisibility) {
            SidebarView(selection: $selection)
                .navigationSplitViewColumnWidth(MacLibraryLayout.sidebarWidth)
        } detail: {
            NavigationStack(path: $macPath) {
                VStack {
                    detailRoot
                        .withMusicDestinations()
                }
                .toolbar {
                    if showsSearchToolbar && search.showsSourceSwitcher {
                        ToolbarItem(placement: .primaryAction) {
                            SearchSourceSwitcher(
                                selection: Bindable(search).enabledSources,
                                sources: search.availableSources
                            )
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }
                }
            }
            .overlay(alignment: .top) {
                if showsSearchToolbar && !player.showNowPlaying {
                    MacSearchSuggestionsOverlay()
                }
            }
        }
        .inspector(isPresented: Bindable(player).isInspectorPresented) {
            ZStack {
                Group {
                    switch player.inspector {
                    case .lyrics:
                        LyricsInspectorView()
                    case .queue:
                        QueueInspectorView()
                    }
                }
                .id(player.inspector)
                .transition(.opacity)
            }
            .animation(reduceMotion ? nil : PlaybackControlMotion.stateChange, value: player.inspector)
            .toolbar {
                // Keep the toolbar region stable without creating a control group.
                ToolbarSpacer(.flexible, placement: .primaryAction)
                    .hidden()
            }
            .inspectorColumnWidth(MacLibraryLayout.inspectorWidth)
            .ignoresSafeArea()
        }
        .onChange(of: selection) {
            if !macPath.isEmpty {
                macPath.removeAll()
            }
        }
    }
#endif

    private var showsSearchToolbar: Bool {
        // Keep toolbar items mounted while playback covers the page.
        macPath.isEmpty && selection == .search
    }

#if !os(macOS)

    private var iosTabShell: some View {
        TabView(selection: navigationTab) {
            Tab("主页", systemImage: "house.fill", value: AppTab.home) {
                NavigationStack(path: navigationPath($homePath)) {
                    HomeView()
                        .mobileMusicPage()
                        .withMusicDestinations()
                }
                .environment(\.recordsCatalogSearchHistory, false)
            }
            Tab("新发现", systemImage: "square.grid.2x2.fill", value: AppTab.browse) {
                NavigationStack(path: navigationPath($browsePath)) {
                    BrowseView()
                        .mobileMusicPage()
                        .withMusicDestinations()
                }
            }
            Tab("电台", systemImage: "dot.radiowaves.left.and.right", value: AppTab.radio) {
                NavigationStack(path: navigationPath($radioPath)) {
                    RadioView()
                        .mobileMusicPage()
                        .withMusicDestinations()
                }
            }
            Tab("资料库", systemImage: "play.square.stack.fill", value: AppTab.library) {
                NavigationStack(path: navigationPath($libraryPath)) {
                    LibraryHomeView()
                        .mobileMusicPage()
                        .withMusicDestinations()
                }
            }
            Tab("搜索", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                NavigationStack(path: navigationPath($searchPath)) {
                    SearchView()
                        .mobileMusicPage()
                        .withMusicDestinations()
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerView()
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(appTheme.accentText(in: colorScheme))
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
        guard !(error is CancellationError) else { return }
        collectionErrorMessage = error.localizedDescription
        isShowingCollectionError = true
    }
}
