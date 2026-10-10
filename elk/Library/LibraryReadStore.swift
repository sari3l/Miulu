import Foundation
import Observation
import SwiftData

/// The only model graph exposed to presentation code. Every revision consists
/// of independent values, so an old screen stays readable while a private
/// transaction deletes or merges the corresponding persistent objects.
@MainActor @Observable
final class LibraryReadStore {
    nonisolated enum PublicationError: LocalizedError {
        case pendingChanges
        case missingCommittedRecords
        case staleReadBaseline

        var errorDescription: String? {
            switch self {
            case .pendingChanges: "资料库仍有待保存的修改，暂时无法完成同步。"
            case .missingCommittedRecords: "资料库更新尚未完成，请重试。"
            case .staleReadBaseline: "资料库正在更新，请稍后重试。"
            }
        }
    }

    private(set) var snapshot: LibraryReadSnapshot = .empty
    @ObservationIgnored private(set) var isLoaded = false

    @MainActor private final class Entry {
        weak var container: ModelContainer?
        weak var publicationContext: ModelContext?
        let store = LibraryReadStore()
        init(_ container: ModelContainer) { self.container = container }
    }
    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func shared(in context: ModelContext) -> LibraryReadStore {
        entries = entries.filter { $0.value.container != nil }
        let id = ObjectIdentifier(context.container)
        let entry: Entry
        if let existing = entries[id], existing.container === context.container {
            entry = existing
        } else {
            entry = Entry(context.container)
            entries[id] = entry
        }
        if entry.publicationContext !== context {
            entry.publicationContext = context
            LibraryPersistence.registerReadPublication(in: context) { publicationContext in
                try await reloadWithExclusiveAccess(in: publicationContext)
            }
        }
        return entry.store
    }

    static func reload(in context: ModelContext) async throws {
        _ = shared(in: context)
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            try await reloadWithExclusiveAccess(in: context)
        }
    }

    /// Commands read the last published commit under the same lease used by
    /// writers. Recovery and any compatibility baseline save run before this
    /// boundary, so a small command does not need to read the whole database.
    static func snapshotWithExclusiveAccess(in context: ModelContext) async throws -> LibraryReadSnapshot {
        LibraryPersistence.preconditionHasWriteAccess(in: context)
        guard !context.hasChanges else { throw PublicationError.pendingChanges }
        let store = shared(in: context)
        if !store.isLoaded { try await reloadWithExclusiveAccess(in: context) }
        return store.snapshot
    }

    /// Used after a durable write. This obligation is not canceled when its
    /// initiating view disappears; a failed read keeps the old, safe value graph
    /// and installs recovery before the next mutation can begin.
    static func reloadWithExclusiveAccess(in context: ModelContext) async throws {
        LibraryPersistence.preconditionHasWriteAccess(in: context)
        do {
            try await readAndPublish(in: context)
        } catch {
            LibraryPersistence.requireRecovery(in: context) { recoveryContext in
                try await readAndPublish(in: recoveryContext)
            }
            throw error
        }
    }

    private static func readAndPublish(in context: ModelContext) async throws {
        guard !context.hasChanges else { throw PublicationError.pendingChanges }
        let value = try await readSnapshot(in: context.container)
        // A compatibility caller may have bypassed the write gate during the
        // await. Keep its edits and the previous safe snapshot until recovery.
        guard !context.hasChanges else { throw PublicationError.pendingChanges }
        publish(value, in: context)
    }

    static func publish(_ snapshot: LibraryReadSnapshot, in context: ModelContext) {
        LibraryPersistence.preconditionHasWriteAccess(in: context)
        let store = shared(in: context)
        store.snapshot = snapshot
        store.isLoaded = true
        LibraryPersistence.publishExternalCommit(in: context)
    }

    nonisolated private static func readSnapshot(in container: ModelContainer) async throws -> LibraryReadSnapshot {
        // The complete fetch/relationship/JSON-to-value work belongs to the
        // worker. Neither the model context nor any model is returned to the UI.
        let task = Task.detached(priority: .userInitiated) {
            let reader = LibrarySnapshotReader(modelContainer: container)
            return try await reader.read()
        }
        return try await task.value
    }
}

@ModelActor
private actor LibrarySnapshotReader {
    func read() throws -> LibraryReadSnapshot {
        assert(!Thread.isMainThread)
        modelContext.autosaveEnabled = false
        return try LibraryReadSnapshot.capture(in: modelContext)
    }
}
