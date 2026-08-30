import SwiftUI
import SwiftData

@main
struct elkApp: App {
    @State private var player: PlayerController
    @State private var search: SearchState
    @State private var accounts: MusicAccountStore
    @State private var library: LibraryCollectionStore

    init() {
        let registry = MusicSourceRegistry(
            netease: NeteaseMusicService.shared,
            qq: QQMusicService.shared,
            joox: JooxMusicService.shared
        )
        let catalog = MusicCatalogService(registry: registry)
        let library = LibraryCollectionStore(registry: registry)
        _library = State(initialValue: library)
        _player = State(initialValue: PlayerController(catalog: catalog, library: library))
        _search = State(initialValue: SearchState(catalog: catalog))
        _accounts = State(initialValue: MusicAccountStore(registry: registry))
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
            ContentView()
                .environment(player)
                .environment(search)
                .environment(accounts)
                .environment(library)
        }
#if os(macOS)
        .windowStyle(.hiddenTitleBar)
#endif
        .modelContainer(sharedModelContainer)
    }
}
