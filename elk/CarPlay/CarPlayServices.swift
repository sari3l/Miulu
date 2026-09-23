#if os(iOS)
import SwiftData

/// The phone and the CarPlay scene share the app's existing objects and context.
/// Startup must not depend on ContentView appearing (CarPlay can launch us first).
@MainActor
final class CarPlayServices {
    static var shared: CarPlayServices?

    let player: PlayerController
    let library: LibraryCollectionStore
    let accounts: MusicAccountStore
    let discovery: MusicDiscoveryStore
    let search: SearchState
    let context: ModelContext
    private var prepared = false
    private var bootstrapTask: Task<Void, Error>?

    init(player: PlayerController, library: LibraryCollectionStore,
         accounts: MusicAccountStore, discovery: MusicDiscoveryStore, search: SearchState,
         context: ModelContext) {
        self.player = player
        self.library = library
        self.accounts = accounts
        self.discovery = discovery
        self.search = search
        self.context = context
    }

    func prepareLocalLibrary() throws {
        guard !prepared else { return }
        try LegacyMockCatalogCleanup.run(in: context)
        try library.bootstrap(in: context)
        player.attach(to: context)
        prepared = true
    }

    func bootstrap() async throws {
        try prepareLocalLibrary()
        if let bootstrapTask {
            try await bootstrapTask.value
            return
        }
        let task = Task { @MainActor in
            await accounts.bootstrap()
            try await library.syncAccountPlaylists(
                accounts: accounts.activeAccounts, context: context, forceRefresh: false
            )
        }
        bootstrapTask = task
        do {
            try await task.value
        } catch {
            bootstrapTask = nil
            throw error
        }
    }
}
#endif
