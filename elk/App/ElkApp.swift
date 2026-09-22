import SwiftUI
import SwiftData

@main
struct ElkApp: App {
    @State private var player: PlayerController
    @State private var search: SearchState
    @State private var accounts: MusicAccountStore
    @State private var library: LibraryCollectionStore
#if os(macOS)
    private let desktopLyricsController: DesktopLyricsPanelController
#endif

    init() {
        let registry = MusicSourceRegistry(
            netease: NeteaseMusicService.shared,
            qq: QQMusicService.shared,
            joox: JooxMusicService.shared
        )
        let catalog = MusicCatalogService(registry: registry)
        let library = LibraryCollectionStore(registry: registry)
        let player = PlayerController(catalog: catalog, library: library)
        let accounts = MusicAccountStore(registry: registry)
        _library = State(initialValue: library)
        _player = State(initialValue: player)
        _search = State(initialValue: SearchState(catalog: catalog))
        _accounts = State(initialValue: accounts)
#if os(iOS)
        CarPlayServices.shared = CarPlayServices(
            player: player, library: library, accounts: accounts,
            context: sharedModelContainer.mainContext
        )
#endif
#if os(macOS)
        desktopLyricsController = DesktopLyricsPanelController(player: player)
#endif
    }

    var sharedModelContainer: ModelContainer = {
        let schema = Schema(ElkSchema.models)
        let configuration = ModelConfiguration(
            "elk-v2",
            schema: schema,
            isStoredInMemoryOnly: false
        )
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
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
                ElkSettingsView { isDesktopLyricsEnabled in
                    desktopLyricsController.sync(with: isDesktopLyricsEnabled)
                }
                .environment(accounts)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
#else
        WindowGroup {
            mainContent
        }
        .modelContainer(sharedModelContainer)
#endif
    }

    private var mainContent: some View {
        AppThemeContainer {
            ContentView()
                .environment(player)
                .environment(search)
                .environment(accounts)
                .environment(library)
        }
    }
}
