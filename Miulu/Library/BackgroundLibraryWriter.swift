import Foundation
import SwiftData

/// A private writer never returns SwiftData models or a ModelContext. The
/// caller retains the container write lease through receipt hydration.
nonisolated enum BackgroundLibraryWriter {
    enum Outcome: Sendable {
        case committed(LibraryWriteReceipt)
    }

    struct Result<Value: Sendable>: Sendable {
        let value: Value
        let receipt: LibraryWriteReceipt
    }

    /// The synchronous command is confined to the fresh writer's executor.
    /// Callers capture only values/IDs; models cannot be its Sendable result.
    static func write<Value: Sendable>(
        in container: ModelContainer, ticket: LibraryCommitTicket? = nil,
        hooks: LibraryWriteHooks? = nil,
        baseline: LibraryReadSnapshot? = nil,
        readScope: LibraryReadUpdateScope = .full,
        _ body: @escaping @Sendable (ModelContext, LocalEntityEngine) throws -> Value
    ) async throws -> Result<Value> {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            try ticket?.checkActive()
            let worker = BackgroundLibraryTransaction(modelContainer: container)
            return try await worker.write(ticket: ticket, hooks: hooks, baseline: baseline, readScope: readScope, body)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            ticket?.revoke()
            task.cancel()
        }
    }

    static func apply(_ snapshots: [MusicTrackSnapshot], to playlistID: UUID,
                      source: CatalogSource, ownerAccountID: String?,
                      in container: ModelContainer, ticket: LibraryCommitTicket,
                      progress: (@Sendable (PlaylistSyncProgress) -> Void)? = nil,
                      hooks: LibraryWriteHooks? = nil) async throws -> Outcome {
        // Creating an actor off-main alone is insufficient. The entire value
        // job is launched here, and every model remains in that fresh actor.
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            try ticket.checkActive()
            let worker = BackgroundLibraryTransaction(modelContainer: container)
            return try await worker.apply(snapshots, to: playlistID, source: source,
                                          ownerAccountID: ownerAccountID, ticket: ticket,
                                          progress: progress, hooks: hooks)
        }
        return try await withTaskCancellationHandler {
            // A successful save is irreversible. Do not check cancellation
            // after task.value and lose the receipt of an admitted commit.
            try await task.value
        } onCancel: {
            ticket.revoke()
            task.cancel()
        }
    }
}

@ModelActor
private actor BackgroundLibraryTransaction {
    func write<Value: Sendable>(ticket: LibraryCommitTicket?, hooks: LibraryWriteHooks?,
                               baseline: LibraryReadSnapshot?, readScope: LibraryReadUpdateScope,
                               _ body: @Sendable (ModelContext, LocalEntityEngine) throws -> Value) async throws -> BackgroundLibraryWriter.Result<Value> {
        assert(!Thread.isMainThread, "The complete library write job must run off the main thread")
        hooks?.report(.entry)
        modelContext.autosaveEnabled = false
        let engine = LocalEntityEngine(context: modelContext, tracksChanges: true,
                                       requireActive: { try ticket?.checkActive(); try Task.checkCancellation() })
        do {
            try engine.checkActive()
            let value = try body(modelContext, engine)
            hooks?.report(.identityWork)
            let receipt = try engine.commitReceipt(in: modelContext, baseline: baseline, readScope: readScope)
            try Task.checkCancellation()
            hooks?.report(.beforeCommitAdmission)
            try ticket?.admitCommit()
            hooks?.report(.beforeSave)
            try hooks?.beforeSave?()
            try modelContext.save()
            // Neither cancellation nor ticket revocation can discard a commit.
            let result = BackgroundLibraryWriter.Result(value: value, receipt: receipt)
            hooks?.report(.saved)
            if let afterSaved = hooks?.afterSaved { await afterSaved() }
            withExtendedLifetime(engine) {}
            return result
        } catch {
            modelContext.rollback()
            engine.invalidateImportIndexes(in: modelContext)
            hooks?.report(.rolledBack)
            withExtendedLifetime(engine) {}
            throw error
        }
    }

    func apply(_ snapshots: [MusicTrackSnapshot], to playlistID: UUID,
               source: CatalogSource, ownerAccountID: String?,
               ticket: LibraryCommitTicket,
               progress: (@Sendable (PlaylistSyncProgress) -> Void)?,
               hooks: LibraryWriteHooks?) async throws -> BackgroundLibraryWriter.Outcome {
        assert(!Thread.isMainThread, "The complete library write job must run off the main thread")
        hooks?.report(.entry)
        modelContext.autosaveEnabled = false
        let engine = LocalEntityEngine(context: modelContext,
                                       tracksChanges: true, requireActive: { try ticket.checkActive() })
        var descriptor = FetchDescriptor<Playlist>(predicate: #Predicate { $0.localID == playlistID })
        descriptor.fetchLimit = 1
        guard let playlist = try modelContext.fetch(descriptor).first else {
            throw BackgroundLibraryWriteError.missingPlaylist
        }
        guard playlist.ownership == .account, playlist.source == source,
              playlist.ownerAccountID == ownerAccountID else { throw CancellationError() }
        engine.capture(playlist)
        var committedReceipt: LibraryWriteReceipt?
        let receive: (@Sendable (PlaylistSyncProgress) -> Void)?
        if progress != nil || hooks != nil {
            receive = { value in
                // The importer emits this synchronously after the actual
                // engine.track work, before any actor suspension.
                if value.phase == .organizingTracks, value.completed > 0 { hooks?.report(.identityWork) }
                progress?(value)
            }
        } else { receive = nil }
        do {
            try await AccountPlaylistImportJob.apply(
                snapshots, to: playlist, in: modelContext, engine: engine,
                isolation: self, progress: receive
            ) { context in
                assert(!Thread.isMainThread, "The actual store save must run off the main thread")
                engine.capture(playlist)
                let receipt = try engine.commitReceipt(in: context)
                try Task.checkCancellation()
                hooks?.report(.beforeCommitAdmission)
                try ticket.admitCommit()
                // No suspension or cancellation check between admission, save,
                // and receipt retention. Revocation after admission waits for
                // the caller's handoff rather than pretending to undo this save.
                hooks?.report(.beforeSave)
                try hooks?.beforeSave?()
                try context.save()
                committedReceipt = receipt
                hooks?.report(.saved)
            }
            guard let committedReceipt else { preconditionFailure("Import completed without its commit receipt") }
            // This diagnostic suspension is after the immutable receipt was
            // retained. Cancellation here must never turn a commit into abort.
            if let afterSaved = hooks?.afterSaved { await afterSaved() }
            return .committed(committedReceipt)
        } catch {
            hooks?.report(.rolledBack)
            throw error
        }
    }
}
