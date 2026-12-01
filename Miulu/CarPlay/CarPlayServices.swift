#if os(iOS)
import Foundation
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
    private var preparationTask: Task<Void, Error>?
    private var preparationRevision = UUID()
    private var bootstrapTask: Task<Void, Error>?
    private var bootstrapRevision = UUID()

    init(player: PlayerController, library: LibraryCollectionStore,
         accounts: MusicAccountStore, discovery: MusicDiscoveryStore, search: SearchState,
         context: ModelContext) {
        self.player = player
        self.library = library
        self.accounts = accounts
        self.discovery = discovery
        self.search = search
        self.context = context
        LibraryPersistence.configure(context)
    }

    func prepareLocalLibrary() async throws {
        guard !prepared else { return }
        if let preparationTask {
            try await preparationTask.value
            try Task.checkCancellation()
            return
        }
        let revision = UUID()
        preparationRevision = revision
        let task = Task { @MainActor in
            try await LibraryPersistence.withExclusiveAccess(in: context) {
                try await BackgroundLibraryStartup.prepare(in: context.container)
            }
            try await library.bootstrap(in: context)
            try await LibraryReadStore.reload(in: context)
            player.attach(to: context)
            prepared = true
        }
        preparationTask = task
        do {
            try await task.value
            if preparationRevision == revision { preparationTask = nil }
        } catch {
            if preparationRevision == revision { preparationTask = nil }
            throw error
        }
        // A disconnected scene may stop waiting; shared startup belongs to
        // the application and must not be cancelled by that scene.
        try Task.checkCancellation()
    }

    func bootstrap() async throws {
        try await prepareLocalLibrary()
        if let bootstrapTask {
            try await bootstrapTask.value
            try Task.checkCancellation()
            return
        }
        let revision = UUID()
        bootstrapRevision = revision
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
            if bootstrapRevision == revision { bootstrapTask = nil }
            throw error
        }
        try Task.checkCancellation()
    }
}
#endif
