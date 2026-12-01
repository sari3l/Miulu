import Foundation
import OSLog
import SwiftData

nonisolated struct PlaylistSyncProgress: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case waiting, fetching, validating, organizingTracks, preparingEntries, saving
    }
    let phase: Phase
    let completed: Int
    let total: Int?
}

private nonisolated struct PlaylistSyncProgressReporter {
    private let receive: @Sendable (PlaylistSyncProgress) -> Void
    private var last: PlaylistSyncProgress?
    private var publishedAt = ContinuousClock.now

    init(_ receive: @escaping @Sendable (PlaylistSyncProgress) -> Void) { self.receive = receive }

    mutating func report(_ phase: PlaylistSyncProgress.Phase, completed: Int = 0, total: Int? = nil) {
        let value = PlaylistSyncProgress(phase: phase, completed: completed, total: total)
        guard value != last else { return }
        let now = ContinuousClock.now
        guard last?.phase != phase || last?.total != total || completed == total
                || completed - (last?.completed ?? 0) >= 64
                || now - publishedAt >= .milliseconds(100) else { return }
        last = value
        publishedAt = now
        receive(value)
    }
}

/// Provider responses are values; persistent models stay on their owning actor.
/// Only the final membership replacement changes the visible playlist.
@MainActor
enum AccountPlaylistImporter {
    static func apply(_ snapshots: [MusicTrackSnapshot], to playlist: LibraryPlaylistValue,
                      in context: ModelContext, progress: (@MainActor (PlaylistSyncProgress) -> Void)? = nil,
                      hooks: LibraryWriteHooks? = nil) async throws {
        _ = LibraryReadStore.shared(in: context)
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            try await applyWithExclusiveAccess(snapshots, to: playlist, in: context, progress: progress, hooks: hooks)
        }
    }

    static func applyWithExclusiveAccess(_ snapshots: [MusicTrackSnapshot], to playlist: LibraryPlaylistValue,
                                        in context: ModelContext,
                                        progress: (@MainActor (PlaylistSyncProgress) -> Void)? = nil,
                                        hooks: LibraryWriteHooks? = nil) async throws {
        LibraryPersistence.preconditionHasWriteAccess(in: context)
        let snapshot = try await LibraryReadStore.snapshotWithExclusiveAccess(in: context)
        guard let current = snapshot.playlistsByID[playlist.localID],
              current.source == playlist.source, current.ownerAccountID == playlist.ownerAccountID,
              current.providerID == playlist.providerID, current.ownership == .account else { throw CancellationError() }
        let ticket = LibraryCommitTicket()
        defer { ticket.finish() }
        let (stream, continuation) = AsyncStream<PlaylistSyncProgress>.makeStream()
        let consumer = Task { @MainActor in for await value in stream { progress?(value) } }
        let receive: (@Sendable (PlaylistSyncProgress) -> Void)?
        if progress != nil { receive = { @Sendable value in _ = continuation.yield(value) } }
        else { receive = nil }
        let outcome: BackgroundLibraryWriter.Outcome
        do {
            outcome = try await BackgroundLibraryWriter.apply(snapshots, to: current.localID,
                source: current.source, ownerAccountID: current.ownerAccountID, in: context.container,
                ticket: ticket, progress: receive, hooks: hooks)
        } catch {
            continuation.finish(); await consumer.value
            throw error
        }
        continuation.finish(); await consumer.value
        switch outcome {
        case .committed(let receipt): try await CatalogSearchImporter.publish(receipt, in: context)
        }
    }

    /// Older app versions could leave invisible durable staging rows. Current
    /// private imports hold the same lease and commit only once, so recovery
    /// cannot race an active import or delete user memberships.
    static func discardAbandonedEntries(in context: ModelContext, hooks: LibraryWriteHooks? = nil) async throws {
        _ = LibraryReadStore.shared(in: context)
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            try await discardAbandonedEntriesWithExclusiveAccess(in: context, hooks: hooks)
        }
    }
    fileprivate static func discardAbandonedEntriesWithExclusiveAccess(in context: ModelContext,
                                                                       hooks: LibraryWriteHooks? = nil) async throws {
        LibraryPersistence.preconditionHasWriteAccess(in: context)
        let result = try await BackgroundLibraryWriter.write(in: context.container, hooks: hooks) { context, engine in
            let prefix = "elk-account-import:"
            let descriptor = FetchDescriptor<PlaylistEntry>(predicate: #Predicate {
                $0.playlist == nil && ($0.remoteEntryID?.starts(with: prefix) ?? false)
            })
            let entries = try context.fetch(descriptor)
            engine.retainForTransaction(entries)
            for entry in entries {
                try engine.checkActive()
                guard !entry.isDeleted, entry.playlist == nil else { continue }
                engine.capture(entry)
                context.delete(entry)
            }
        }
        try await CatalogSearchImporter.publish(result.receipt, in: context)
    }

    static func membershipVersion(of playlist: Playlist) -> [UUID: Int] {
        AccountPlaylistImportJob.membershipVersion(of: playlist)
    }
}

/// One atomic import algorithm, executed on its private ModelActor context.
/// All models and the context-owned identity engine stay on `isolation`.
nonisolated enum AccountPlaylistImportJob {
    static func apply(_ snapshots: [MusicTrackSnapshot], to playlist: Playlist,
                      in context: ModelContext, engine: LocalEntityEngine,
                      isolation: isolated (any Actor),
                      marker suppliedMarker: String? = nil,
                      progress: (@Sendable (PlaylistSyncProgress) -> Void)? = nil,
                      commitSave: (ModelContext) throws -> Void) async throws {
        let marker = suppliedMarker ?? "elk-account-import:" + UUID().uuidString
        var staged: [PlaylistEntry] = []
        do {
            try await perform(snapshots, to: playlist, in: context, marker: marker,
                              staged: &staged, engine: engine, isolation: isolation,
                              progress: progress, commitSave: commitSave)
        } catch {
            // Metadata, identity merges and membership have one durability
            // boundary. An abort never saves cleanup or a partial preparation.
            context.rollback()
            engine.invalidateImportIndexes(in: context)
            throw error
        }
    }

    static func membershipVersion(of playlist: Playlist) -> [UUID: Int] {
        Dictionary(playlist.entries.map { ($0.localID, $0.position) }, uniquingKeysWith: { first, _ in first })
    }

    private static func perform(_ snapshots: [MusicTrackSnapshot], to playlist: Playlist,
                                in context: ModelContext, marker: String,
                                staged: inout [PlaylistEntry], engine: LocalEntityEngine,
                                isolation: isolated (any Actor),
                                progress receive: (@Sendable (PlaylistSyncProgress) -> Void)?,
                                commitSave: (ModelContext) throws -> Void) async throws {
        var progress = receive.map(PlaylistSyncProgressReporter.init)
        try checkActive(playlist, in: context)
        try engine.checkActive()
        progress?.report(.validating, total: snapshots.count)
        let originalMembershipValues = try membershipValues(of: playlist, in: context)
        let source = playlist.source
        // Only values cross executors. Identity reconciliation and every
        // SwiftData access remain on the context's owning actor.
        let valueTask = Task.detached(priority: .userInitiated) {
            let references = try await preparedValues(snapshots, source: source, progress: receive)
            let version = Dictionary(originalMembershipValues, uniquingKeysWith: { first, _ in first })
            return AccountImportPreparation(membership: version, preferredReferences: references)
        }
        let preparation = try await withTaskCancellationHandler {
            let result = try await valueTask.value
            try Task.checkCancellation()
            return result
        } onCancel: { valueTask.cancel() }
        try checkActive(playlist, in: context)
        try engine.checkActive()
        let originalMembership = preparation.membership

        progress?.report(.organizingTracks, total: snapshots.count)
        var index = try await engine.importIndex(in: context, isolation: isolation)
        defer { withExtendedLifetime(index) {} }
        var budget = LibraryWorkBudget()
        var imported: [CatalogTrackReference] = []
        var seen = Set<String>()
        for (offset, snapshot) in snapshots.enumerated() {
            try checkActive(playlist, in: context)
            try engine.checkActive()
            if !index.isValid { index = try await engine.importIndex(in: context, isolation: isolation) }
            let record = try engine.track(snapshot, in: context)
            if let reference = preparation.preferredReferences[offset] ?? record.providerReferences.first,
               seen.insert(reference.searchID).inserted {
                imported.append(reference)
            }
            progress?.report(.organizingTracks, completed: offset + 1, total: snapshots.count)
            try await budget.checkpoint(isolation: isolation)
        }
        try await budget.checkpoint(isolation: isolation)

        try checkActive(playlist, in: context)
        try engine.checkActive()
        progress?.report(.preparingEntries)
        var reusable: [String: (entry: PlaylistEntry, reference: CatalogTrackReference, data: Data?)] = [:]
        let oldEntries = playlist.orderedEntries
        let preparationTotal = oldEntries.count * 2 + imported.count
        progress?.report(.preparingEntries, total: preparationTotal)
        var encodedInputs: [Data?] = []
        encodedInputs.reserveCapacity(oldEntries.count)
        for entry in oldEntries {
            try checkActive(playlist, in: context)
            try engine.checkActive()
            guard entry.modelContext === context, !entry.isDeleted, entry.playlist === playlist else { throw CancellationError() }
            encodedInputs.append(entry.providerReferenceData)
            progress?.report(.preparingEntries, completed: encodedInputs.count, total: preparationTotal)
            try await budget.checkpoint(isolation: isolation)
        }
        let dataInputs = encodedInputs
        let referenceInputs = imported
        let decodeTask = Task.detached(priority: .userInitiated) {
            let encoder = JSONEncoder()
            var encoded: [CatalogTrackReference: Data] = [:]
            // Encode only the deduplicated references actually selected after
            // reconciliation, preserving fallback/duplicate endpoint semantics.
            for reference in referenceInputs {
                try Task.checkCancellation()
                encoded[reference] = try encoder.encode(reference)
            }
            let decoder = JSONDecoder()
            let decoded = try dataInputs.map { data -> CatalogTrackReference? in
                try Task.checkCancellation()
                return data.flatMap { try? decoder.decode(CatalogTrackReference.self, from: $0) }
            }
            return AccountImportValues(decodedReferences: decoded, encodedReferences: encoded)
        }
        let values = try await withTaskCancellationHandler {
            let result = try await decodeTask.value
            try Task.checkCancellation()
            return result
        } onCancel: { decodeTask.cancel() }
        try checkActive(playlist, in: context)
        try engine.checkActive()
        for (offset, entry) in oldEntries.enumerated() {
            try checkActive(playlist, in: context)
            try engine.checkActive()
            guard entry.modelContext === context, !entry.isDeleted, entry.playlist === playlist else { throw CancellationError() }
            let decoded = values.decodedReferences[offset]
            let reference = decoded ?? entry.track?.providerReference ?? entry.record?.providerReferences.first
            if let reference, reusable[reference.searchID] == nil {
                reusable[reference.searchID] = (entry, reference, decoded == nil ? nil : dataInputs[offset])
            }
            progress?.report(.preparingEntries, completed: oldEntries.count + offset + 1, total: preparationTotal)
            try await budget.checkpoint(isolation: isolation)
        }

        var prepared: [(PlaylistEntry, CatalogTrackReference, Data)] = []
        for (position, reference) in imported.enumerated() {
            try checkActive(playlist, in: context)
            try engine.checkActive()
            let entry: PlaylistEntry
            let data: Data
            if let existing = reusable[reference.searchID] {
                entry = existing.entry
                guard entry.modelContext === context, !entry.isDeleted, entry.playlist === playlist else { throw CancellationError() }
                // JSON key order is not identity. Preserve a valid encoding of
                // the same complete endpoint so unchanged syncs do not dirty
                // every entry. Nil/invalid data still receives a repaired value.
                if existing.reference == reference, let saved = existing.data { data = saved }
                else { data = try values.encodedReferences[reference] ?? JSONEncoder().encode(reference) }
            }
            else {
                if !index.isValid { index = try await engine.importIndex(in: context, isolation: isolation) }
                guard let record = index.record(for: reference) else { throw CancellationError() }
                data = try values.encodedReferences[reference] ?? JSONEncoder().encode(reference)
                entry = PlaylistEntry(position: position, remoteEntryID: marker)
                entry.record = record
                entry.providerReferenceData = data
                context.insert(entry)
                staged.append(entry)
                // These inserts stay invisible in this private transaction
                // until the complete playlist and metadata commit together.
            }
            prepared.append((entry, reference, data))
            progress?.report(.preparingEntries, completed: oldEntries.count * 2 + position + 1, total: preparationTotal)
            try await budget.checkpoint(isolation: isolation)
        }
        progress?.report(.saving)
        try await budget.checkpoint(isolation: isolation)
        // Give the narrowly observing status view a chance to display saving.
        // All liveness/session/membership checks still run after this yield.
        if progress != nil { try await Task.sleep(for: .milliseconds(1)) }

        if !index.isValid { index = try await engine.importIndex(in: context, isolation: isolation) }
        try checkActive(playlist, in: context)
        try engine.checkActive()
        // Edits made while yielding take precedence over the older server
        // response. A later refresh can fetch their new remote state.
        guard membershipVersion(of: playlist) == originalMembership else { throw CancellationError() }
        guard prepared.allSatisfy({ $0.0.modelContext === context && !$0.0.isDeleted }) else { throw CancellationError() }
        // No suspension inside the commit: cancellation never exposes a
        // half-replaced remote playlist or deletes the previous membership.
        let newEntries = prepared.map { $0.0 }
        let retainedIDs = Set(newEntries.map(\.localID))
        // Resolve after the last suspension: another import/playback action may
        // have merged a recording while this batch was preparing its entries.
        let records = try prepared.map { value -> LocalTrackRecord in
            guard let record = index.record(for: value.1) else { throw CancellationError() }
            return record
        }
        // UI reads immutable values. Retired entries remain confined to this
        // transaction and are retained through the final save/rollback.
        engine.retainForTransaction(oldEntries)
        for entry in oldEntries where !retainedIDs.contains(entry.localID) { engine.capture(entry) }
        for (position, value) in prepared.enumerated() {
            let (entry, _, data) = value
            let record = records[position]
            if entry.modelContext == nil { context.insert(entry) }
            if entry.position != position { entry.position = position }
            if entry.record !== record { entry.record = record }
            if entry.track != nil { entry.track = nil }
            if entry.providerReferenceData != data { entry.providerReferenceData = data }
            if entry.remoteEntryID == marker { entry.remoteEntryID = nil }
        }
        // SwiftData's to-many relationship has no stable storage order.
        // Positions carry provider order; only changed membership needs a
        // relationship replacement. The version was rechecked above with
        // no suspension since, so its keys are the current member IDs.
        if Set(originalMembership.keys) != retainedIDs { playlist.entries = newEntries }
        for entry in oldEntries where !retainedIDs.contains(entry.localID) { context.delete(entry) }
        if playlist.remoteTrackCount != prepared.count { playlist.remoteTrackCount = prepared.count }
        playlist.lastSyncedAt = .now
        try commitSave(context)
    }


    private static func checkActive(_ playlist: Playlist, in context: ModelContext) throws {
        try Task.checkCancellation()
        guard playlist.modelContext === context, !playlist.isDeleted else { throw CancellationError() }
    }

    private static func membershipValues(of playlist: Playlist, in context: ModelContext) throws -> [(UUID, Int)] {
        // A pending deletion is omitted by fetch even when the relationship
        // still exposes its entry until save. Preserve the existing in-memory
        // version contract for every pending edit; optimize only a clean store.
        if context.hasChanges { return playlist.entries.map { ($0.localID, $0.position) } }
        let playlistID = playlist.localID
        var descriptor = FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.playlist?.localID == playlistID })
        descriptor.propertiesToFetch = [\.localID, \.position]
        descriptor.includePendingChanges = true
        // Capture all scalar values before suspending: a paged/yielding read
        // could otherwise accept a mixture of membership versions. Fetching
        // just these columns avoids faulting the whole relationship graph.
        return try context.fetch(descriptor).map { ($0.localID, $0.position) }
    }

    private static func preparedValues(_ snapshots: [MusicTrackSnapshot], source: CatalogSource,
                                                   progress: (@Sendable (PlaylistSyncProgress) -> Void)?) async throws -> [CatalogTrackReference?] {
        try Task.checkCancellation()
        var references: [CatalogTrackReference?] = []
        references.reserveCapacity(snapshots.count)
        var publishedAt = ContinuousClock.now
        for (offset, snapshot) in snapshots.enumerated() {
            try Task.checkCancellation()
            guard snapshot.source == source,
                  snapshot.artistSnapshots.allSatisfy({ $0.source == snapshot.source }),
                  snapshot.albumSnapshot.map({ $0.source == snapshot.source }) ?? true
            else { throw CatalogSearchImporter.ImportError.mismatchedSource }
            let reference = snapshot.providerReferences.first { $0.searchID == snapshot.id }
            references.append(reference)
            if let progress,
               (offset + 1).isMultiple(of: 64) || offset + 1 == snapshots.count
                || ContinuousClock.now - publishedAt >= .milliseconds(100) {
                progress(.init(phase: .validating, completed: offset + 1, total: snapshots.count))
                publishedAt = .now
            }
        }
        return references
    }
}

private nonisolated struct AccountImportPreparation: Sendable {
    let membership: [UUID: Int]
    let preferredReferences: [CatalogTrackReference?]
}

private nonisolated struct AccountImportValues: Sendable {
    let decodedReferences: [CatalogTrackReference?]
    let encodedReferences: [CatalogTrackReference: Data]
}

/// Recovery only touches invisible staging rows. Keep it independent of the
/// library bootstrap, with one owned operation per active context.
@MainActor
final class AccountPlaylistRecovery {
    private weak var cleanedContext: ModelContext?
    private var pending: (id: UUID, contextID: ObjectIdentifier, task: Task<Void, Never>)?
    private let cleanup: @MainActor (ModelContext) async throws -> Void
    private static let logger = Logger(subsystem: "app.eonsen.elk", category: "LibraryRecovery")

    init(cleanup: @escaping @MainActor (ModelContext) async throws -> Void = {
        try await AccountPlaylistImporter.discardAbandonedEntriesWithExclusiveAccess(in: $0)
    }) {
        self.cleanup = cleanup
    }

    func schedule(in context: ModelContext) {
        let contextID = ObjectIdentifier(context)
        if let current = pending, current.contextID != contextID {
            current.task.cancel()
            pending = nil
        }
        guard cleanedContext !== context, pending == nil else { return }
        let id = UUID()
        let cleanup = cleanup
        let task = Task { @MainActor [weak self] in
            do {
                // Startup and recovery share the same permit. Scheduling this
                // task never recursively acquires from the startup transaction.
                _ = LibraryReadStore.shared(in: context)
                try await LibraryPersistence.withExclusiveAccess(in: context) {
                    try await cleanup(context)
                }
                try Task.checkCancellation()
                guard let self, self.pending?.id == id else { return }
                self.cleanedContext = context
                self.pending = nil
            } catch {
                guard let self, self.pending?.id == id else { return }
                self.pending = nil
                if !(error is CancellationError) {
                    Self.logger.error("Staging recovery failed: \(error.localizedDescription, privacy: .private)")
                }
            }
        }
        pending = (id, contextID, task)
    }
}
