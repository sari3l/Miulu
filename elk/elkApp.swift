import SwiftUI
import SwiftData

@main
struct elkApp: App {
    @State private var player = PlayerController()
    @State private var search = SearchState()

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
            // ponytail: wipe local store while the schema is still moving
            let url = configuration.url
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + suffix))
            }
            do {
                return try ModelContainer(for: schema, configurations: [configuration])
            } catch {
                fatalError("Could not create ModelContainer: \(error)")
            }
        }
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(player)
                .environment(search)
#if os(macOS)
                .toolbar(removing: .title)
#endif
        }
        .modelContainer(sharedModelContainer)
//#if os(macOS)
        .defaultSize(width: 980, height: 650)
//        .windowResizability(.automatic)
//#endif
    }
}
