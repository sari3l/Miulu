import SwiftUI
import SwiftData

@main
struct elkApp: App {
    @State private var player: PlayerController
    @State private var search: SearchState
    @State private var accounts: MusicAccountStore

    init() {
        let registry = MusicSourceRegistry(
            netease: NeteaseMusicService.shared,
            qq: QQMusicService.shared,
            joox: JooxMusicService.shared
        )
        let catalog = MusicCatalogService(registry: registry)
        _player = State(initialValue: PlayerController(catalog: catalog))
        _search = State(initialValue: SearchState(catalog: catalog))
        _accounts = State(initialValue: MusicAccountStore(registry: registry))
    }

    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            Artist.self,
            Album.self,
            Track.self,
            Playlist.self,
            PlaylistEntry.self,
            PlayEvent.self,
            Genre.self,
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            fatalError("Could not create ModelContainer without data loss: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(player)
                .environment(search)
                .environment(accounts)
        }
#if os(macOS)
        .windowStyle(.hiddenTitleBar)
#endif
        .modelContainer(sharedModelContainer)
    }
}
