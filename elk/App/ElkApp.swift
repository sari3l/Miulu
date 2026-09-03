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
        _library = State(initialValue: library)
        _player = State(initialValue: player)
        _search = State(initialValue: SearchState(catalog: catalog))
        _accounts = State(initialValue: MusicAccountStore(registry: registry))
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
        WindowGroup {
            AppThemeContainer {
                ContentView()
                    .environment(player)
                    .environment(search)
                    .environment(accounts)
                    .environment(library)
            }
#if os(macOS)
            .task {
                desktopLyricsController.syncWithStoredPreference()
            }
#endif
        }
#if os(macOS)
        .windowStyle(.hiddenTitleBar)
//        .windowResizability(.contentMinSize)
#endif
        .modelContainer(sharedModelContainer)

#if os(macOS)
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
#endif
    }
}
