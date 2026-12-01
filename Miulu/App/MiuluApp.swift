import SwiftUI
import SwiftData
import OSLog
#if os(iOS)
import Intents
#endif

@main
struct MiuluApp: App {
#if os(iOS)
    @UIApplicationDelegateAdaptor(IOSAppDelegate.self) private var appDelegate
#endif
    @State private var player: PlayerController
    @State private var search: SearchState
    @State private var accounts: MusicAccountStore
    @State private var library: LibraryCollectionStore
    @State private var discovery: MusicDiscoveryStore
    @State private var unlockChannels = UnlockChannelStore.shared
    @State private var experiments = MusicExperimentStore.shared
    @State private var appleMusicAccess = AppleMusicAccess.shared
    @State private var isLibraryReady = false
    @State private var startupError: String?
    @State private var startupTask: Task<Void, Error>?
    @State private var startupRevision = UUID()
    @State private var startupURL: URL?
#if os(iOS)
    @State private var mediaSuggestionError = false
#endif
    @Environment(\.scenePhase) private var scenePhase
#if os(macOS)
    private let desktopLyricsController: DesktopLyricsPanelController
#endif

    init() {
        let experiments = MusicExperimentStore.shared
        let access = experiments.access
        let registry = MusicSourceRegistry(services: [
            .netease: NeteaseMusicService.shared,
            .qq: QQMusicService.shared,
            .joox: JooxMusicService.shared,
            .appleMusic: AppleMusicService.shared,
        ], isSourceEnabled: { source in
            source != .appleMusic || access.isEnabled(.appleMusic)
        })
        let catalog = MusicCatalogService(registry: registry)
        let accounts = MusicAccountStore(registry: registry)
        let library = LibraryCollectionStore(registry: registry, accountSession: { source in
            accounts.playlistMutationAccount(for: source).map {
                .init(accountID: $0.id, version: accounts.sessionVersion(for: source))
            }
        }, commitTicket: { source, session in
            accounts.libraryCommitTicket(for: source, accountID: session.accountID, version: session.version)
        }, rosterCommitTicket: {
            accounts.libraryRosterCommitTicket()
        })
        let player = PlayerController(catalog: catalog, library: library)
        let search = SearchState(catalog: catalog, experiments: experiments)
        let discovery = MusicDiscoveryStore(service: MusicDiscoveryService(registry: registry))
        let unlockChannels = UnlockChannelStore.shared
        experiments.onChange = { experiment in
            switch experiment {
            case .appleMusic:
                accounts.sourceAvailabilityDidChange(for: .appleMusic)
                search.sourceAvailabilityDidChange()
                discovery.sourceAvailabilityDidChange()
                if !experiments.appleMusicEnabled { player.disableExperimentalPlayback(experiment) }
            case .youtubeMusic:
                unlockChannels.experimentalAvailabilityDidChange()
                if !experiments.youtubeMusicEnabled { player.disableExperimentalPlayback(experiment) }
            }
        }
        _library = State(initialValue: library)
        _player = State(initialValue: player)
        _search = State(initialValue: search)
        _accounts = State(initialValue: accounts)
        _discovery = State(initialValue: discovery)
#if os(iOS)
        CarPlayServices.shared = CarPlayServices(
            player: player, library: library, accounts: accounts, discovery: discovery, search: search,
            context: sharedModelContainer.mainContext
        )
#endif
#if os(macOS)
        desktopLyricsController = DesktopLyricsPanelController(player: player)
#endif
    }

    var sharedModelContainer: ModelContainer = {
        let schema = Schema(MiuluSchema.models)
        let configuration = ModelConfiguration(
            "elk-v2",
            schema: schema,
            isStoredInMemoryOnly: false
        )
        do {
            let container = try ModelContainer(for: schema, configurations: [configuration])
            LibraryPersistence.configure(container.mainContext)
            return container
        } catch {
            fatalError("Could not create the elk-v2 ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
#if os(macOS)
        WindowGroup {
            mainContent
                .background {
                    MacWindowMinimumSize(width: 960, height: 600)
                }
                .task {
                    desktopLyricsController.syncWithStoredPreference()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .modelContainer(sharedModelContainer)

        Settings {
            AppThemeContainer {
                MiuluSettingsView { isDesktopLyricsEnabled in
                    desktopLyricsController.sync(with: isDesktopLyricsEnabled)
                }
                .environment(accounts)
                .environment(unlockChannels)
                .environment(experiments)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
#else
        WindowGroup {
#if MIULU_PLAYBACK_DEVICE_TEST
            if ProcessInfo.processInfo.arguments.contains("--playback-device-probe") {
                PlaybackDeviceProbeView()
            } else {
                mainContent
            }
#else
            mainContent
#endif
        }
        .modelContainer(sharedModelContainer)
#endif
    }

    private var mainContent: some View {
        AppThemeContainer {
            Group {
                if isLibraryReady {
                    ContentView(startupURL: startupURL)
                        .environment(\.modelContext, sharedModelContainer.mainContext)
                        .environment(player)
                        .environment(search)
                        .environment(accounts)
                        .environment(library)
                        .environment(discovery)
                        .environment(unlockChannels)
                        .environment(experiments)
                } else if let startupError {
                    VStack(spacing: 16) {
                        Text(startupError)
                        Button("重试") { Task { await prepareLibrary() } }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Keep normal local startup silent until the committed
                    // library is safe to expose to model-backed screens.
                    Color.clear
                        .accessibilityHidden(true)
                }
            }
            .task { await prepareLibrary() }
            .onOpenURL { url in
                if !isLibraryReady { startupURL = url }
            }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                if !isLibraryReady, let url = activity.webpageURL { startupURL = url }
            }
#if os(iOS)
            .onContinueUserActivity("INPlayMediaIntent") { activity in
                guard let intent = activity.interaction?.intent as? INPlayMediaIntent else { return }
                SystemMediaIntentHandler().handle(intent: intent) { response in
                    if response.code == .success {
                        player.presentNowPlaying()
                    } else {
                        mediaSuggestionError = true
                    }
                }
            }
            .alert("暂时无法播放", isPresented: $mediaSuggestionError) {
                Button("好", role: .cancel) {}
            } message: {
                Text("这条播放建议已不可用，请在 Miulu 中重新选择歌曲。")
            }
#endif
        }
        .onChange(of: scenePhase, initial: true) { updateUnlockActivity(refresh: scenePhase == .active) }
        .onChange(of: player.isPlaying) { updateUnlockActivity() }
        .onChange(of: appleMusicAccess.status) {
            search.sourceAvailabilityDidChange()
            discovery.sourceAvailabilityDidChange()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            if experiments.appleMusicEnabled { await appleMusicAccess.refresh() }
            while !Task.isCancelled {
                await accounts.synchronizeAccounts()
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    return
                }
            }
        }
    }

    @MainActor
    private func prepareLibrary() async {
        guard !isLibraryReady else { return }
        if let startupTask {
            _ = try? await startupTask.value
            return
        }
        let revision = UUID()
        startupRevision = revision
        startupError = nil
        let context = sharedModelContainer.mainContext
        LibraryPersistence.configure(context)
        // This app-owned task survives an individual window or scene waiter.
        // No model-backed content is created until it has committed completely.
        let task = Task { @MainActor in
#if os(iOS)
            guard let services = CarPlayServices.shared else { throw CancellationError() }
            try await services.prepareLocalLibrary()
#else
            try await LibraryPersistence.withExclusiveAccess(in: context) {
                try await BackgroundLibraryStartup.prepare(in: context.container)
            }
            try await library.bootstrap(in: context)
            try await LibraryReadStore.reload(in: context)
            player.attach(to: context)
#endif
        }
        startupTask = task
        do {
            try await task.value
            guard startupRevision == revision else { return }
            isLibraryReady = true
        } catch {
            guard startupRevision == revision else { return }
            startupError = "资料库暂时无法打开，请重试。"
            Logger(subsystem: "app.eonsen.elk", category: "Startup")
                .error("Unable to prepare library: \(error.localizedDescription, privacy: .private)")
        }
        if startupRevision == revision { startupTask = nil }
    }

    private func updateUnlockActivity(refresh: Bool = false) {
#if os(iOS)
        player.setLiveLyricsForeground(scenePhase == .active)
#endif
#if os(macOS)
        unlockChannels.setRuntimeActive(true, refresh: refresh)
#else
        unlockChannels.setRuntimeActive(scenePhase == .active || player.isPlaying, refresh: refresh)
#endif
    }
}
