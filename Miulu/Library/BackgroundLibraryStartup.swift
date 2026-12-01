import Foundation
import SwiftData

/// Run once under the container's startup gate, before any view, player or
/// CarPlay controller fetches persistent models. That boundary permits legacy
/// retirement without leaving stale models in a visible main-context graph.
nonisolated enum BackgroundLibraryStartup {
    @discardableResult
    static func prepare(in container: ModelContainer, hooks: LibraryWriteHooks? = nil) async throws -> Bool {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let worker = BackgroundLibraryStartupTransaction(modelContainer: container)
            return try await worker.prepare(hooks: hooks)
        }
        return try await withTaskCancellationHandler {
            // The successful save remains successful even if the presentation
            // waiter is cancelled immediately afterwards.
            try await task.value
        } onCancel: { task.cancel() }
    }
}

@ModelActor
private actor BackgroundLibraryStartupTransaction {
    func prepare(hooks: LibraryWriteHooks?) async throws -> Bool {
        assert(!Thread.isMainThread, "Startup persistence must run off the main thread")
        hooks?.report(.entry)
        modelContext.autosaveEnabled = false
        let engine = LocalEntityEngine(context: modelContext)
        do {
            try LegacyMockCatalogCleanup.runWithExclusiveAccess(in: modelContext, saveChanges: false)
            let hasLegacyRows = try modelContext.fetchCount(FetchDescriptor<Track>()) > 0
                || modelContext.fetchCount(FetchDescriptor<Album>()) > 0
                || modelContext.fetchCount(FetchDescriptor<Artist>()) > 0
            if hasLegacyRows {
                try Task.checkCancellation()
                try engine.reconcileLegacyIdentities(in: modelContext, saveChanges: false)
                hooks?.report(.identityWork)
            }
            let recentKind = PlaylistKind.recentlyPlayed.rawValue
            for playlist in try modelContext.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.kindRaw == recentKind })) {
                try Task.checkCancellation()
                RecentPlaybackHistory.normalize(playlist, in: modelContext)
            }
            if hasLegacyRows {
                try Task.checkCancellation()
                try engine.clearLegacyCache(in: modelContext, identitiesReconciled: true, saveChanges: false)
            }
            // No import is active before the readiness gate opens. Only known,
            // unowned staging rows from a stopped older process are disposable.
            let prefix = "elk-account-import:"
            let abandoned = try modelContext.fetch(FetchDescriptor<PlaylistEntry>(predicate: #Predicate {
                $0.playlist == nil && ($0.remoteEntryID?.starts(with: prefix) ?? false)
            }))
            for entry in abandoned { modelContext.delete(entry) }
            hooks?.report(.beforeCommitAdmission)
            try Task.checkCancellation()
            guard modelContext.hasChanges else { return false }
            // All migration and recovery are one transaction. Failure cannot
            // leave the store midway through retiring its old provider rows.
            hooks?.report(.beforeSave)
            try hooks?.beforeSave?()
            try modelContext.save()
            hooks?.report(.saved)
            if let afterSaved = hooks?.afterSaved { await afterSaved() }
            return true
        } catch {
            modelContext.rollback()
            engine.invalidateImportIndexes(in: modelContext)
            hooks?.report(.rolledBack)
            throw error
        }
    }
}
