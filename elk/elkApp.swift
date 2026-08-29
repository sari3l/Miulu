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
            fatalError("Could not create ModelContainer without data loss: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(player)
                .environment(search)
        }
#if os(macOS)
        .windowStyle(.hiddenTitleBar)
#endif
        .modelContainer(sharedModelContainer)
    }
}
