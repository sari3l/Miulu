import Foundation
import SwiftData

@MainActor private final class PersistenceLatch {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var entered = false
    func wait() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { let value = continuation; continuation = nil; value?.resume() }
}

private actor TicketStartBarrier {
    private var first: CheckedContinuation<Void, Never>?
    func arrive() async {
        if let first { self.first = nil; first.resume(); return }
        await withCheckedContinuation { first = $0 }
    }
}

@main struct LibraryPersistenceChecks {
    enum FixtureFailure: Error { case operation }
    @MainActor static var checks = 0
    @MainActor static func expect(_ condition: Bool, _ message: String) {
        FileHandle.standardOutput.write(Data("\(condition ? "PASS" : "FAIL"): \(message)\n".utf8))
        precondition(condition, message)
        checks += 1
    }
    @MainActor static func until(_ message: String, _ condition: () -> Bool) async throws {
        // Liveness bound only; ordering is established by explicit gates.
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition() {
            precondition(ContinuousClock.now < deadline, message)
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    @MainActor static func container(_ url: URL) throws -> ModelContainer {
        try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(url: url, cloudKitDatabase: .none)])
    }
    @MainActor static func cancelled(_ task: Task<Void, Error>) async throws {
        do { try await task.value; preconditionFailure("Cancelled waiter executed") }
        catch is CancellationError { }
    }

    @MainActor static func gateOrdering(_ folder: URL) async throws {
        let firstContainer = try container(folder.appendingPathComponent("fifo.store"))
        let otherContainer = try container(folder.appendingPathComponent("other.store"))
        let first = ModelContext(firstContainer), second = ModelContext(firstContainer)
        let other = ModelContext(otherContainer)
        let latch = PersistenceLatch()
        var events: [String] = []
        let holder = Task { @MainActor in
            try await LibraryPersistence.withExclusiveAccess(in: first) {
                events.append("holder")
                await latch.wait()
                events.append("holder-end")
            }
        }
        try await until("holder did not acquire") { latch.entered }
        var secondQueued = false, cancelledQueued = false, fourthQueued = false
        let next = Task { @MainActor in
            secondQueued = true
            try await LibraryPersistence.write(in: second) { events.append("second") }
        }
        try await until("second caller never queued") { secondQueued }
        let cancelledWaiter = Task { @MainActor in
            cancelledQueued = true
            try await LibraryPersistence.write(in: first) { events.append("cancelled-body") }
        }
        try await until("cancelled caller never queued") { cancelledQueued }
        let fourth = Task { @MainActor in
            fourthQueued = true
            try await LibraryPersistence.write(in: first) { events.append("fourth") }
        }
        try await until("fourth caller never queued") { fourthQueued }
        cancelledWaiter.cancel()
        try await cancelled(cancelledWaiter)
        try await LibraryPersistence.write(in: other) { events.append("other-container") }
        expect(events == ["holder", "other-container"], "same-container callers suspend; another container progresses; cancelled body never runs")
        expect(!first.autosaveEnabled && !second.autosaveEnabled && !other.autosaveEnabled,
               "every writer context disables implicit autosave")
        latch.release()
        try await holder.value; try await next.value; try await fourth.value
        expect(events == ["holder", "other-container", "holder-end", "second", "fourth"],
               "FIFO is shared across separate contexts and cancellation preserves later waiter order")
        try await LibraryPersistence.barrier(in: first)
        expect(true, "the gate is reusable after queued cancellation")

        let cancelledOwnerLatch = PersistenceLatch()
        var ownerFinished = false, followerStarted = false, followerQueued = false
        let owner = Task { @MainActor in
            try await LibraryPersistence.withExclusiveAccess(in: first) {
                await cancelledOwnerLatch.wait() // deliberately ignores cancellation like a commit handoff
                ownerFinished = true
            }
        }
        try await until("second owner never started") { cancelledOwnerLatch.entered }
        let follower = Task { @MainActor in
            followerQueued = true
            try await LibraryPersistence.write(in: second) {
                precondition(ownerFinished)
                followerStarted = true
            }
        }
        try await until("follower never queued") { followerQueued }
        owner.cancel()
        await Task.yield()
        expect(!followerStarted, "cancelling the current owner cannot release its lease before its body ends")
        cancelledOwnerLatch.release()
        try await owner.value; try await follower.value
        expect(ownerFinished && followerStarted, "handoff completes before a queued writer starts after owner cancellation")
    }

    @MainActor static func baselineAndRollback(_ folder: URL) async throws {
        let url = folder.appendingPathComponent("rollback.store")
        let store = try container(url), context = store.mainContext
        context.autosaveEnabled = false
        let record = LocalTrackRecord(matchKey: "shared")
        record.title = "Original"
        let album = LocalAlbumRecord(matchKey: "shared-album")
        album.title = "Album"; record.album = album
        let playlist = Playlist(source: .mock, providerID: "local", name: "Local", isEditable: true)
        let original = PlaylistEntry(position: 0, playlist: playlist)
        original.record = record
        context.insert(original)
        try context.save()
        let recordID = record.localID, albumID = album.localID, entryID = original.localID
        record.playCount = 7; album.isFavorite = true // existing user baseline, before acquiring
        do {
            try await LibraryPersistence.write(in: context) {
                record.title = "Uncommitted operation"
                album.isFavorite = false
                let added = PlaylistEntry(position: 1, playlist: playlist)
                added.record = record; context.insert(added)
                throw FixtureFailure.operation
            }
            preconditionFailure("operation error swallowed")
        } catch FixtureFailure.operation { }
        expect(record.title == "Original" && record.playCount == 7 && album.isFavorite && !context.hasChanges,
               "failed write rolls back its own changes but preserves the saved pending baseline on the same objects")
        expect(playlist.entries.map(\.localID) == [entryID], "rollback restores exact original relationship membership")
        let reopened = try container(url), reader = ModelContext(reopened)
        let savedRecord = try reader.fetch(FetchDescriptor<LocalTrackRecord>()).first { $0.localID == recordID }!
        let savedAlbum = try reader.fetch(FetchDescriptor<LocalAlbumRecord>()).first { $0.localID == albumID }!
        expect(savedRecord.playCount == 7 && savedRecord.title == "Original" && savedAlbum.isFavorite,
               "new SQLite container confirms baseline persisted and failed operation did not leak")
        try await LibraryPersistence.write(in: context) { record.playCount += 1 }
        expect(record.playCount == 8 && !context.hasChanges, "successful writer after rollback commits and releases cleanly")

        let hold = PersistenceLatch()
        var queued = false, applied = false
        let owner = Task { @MainActor in
            try await LibraryPersistence.withExclusiveAccess(in: context) { await hold.wait() }
        }
        try await until("baseline owner missing") { hold.entered }
        let userEdit = Task { @MainActor in
            queued = true
            try await LibraryPersistence.write(in: context) {
                record.playCount += 1
                album.isFavorite = false
                applied = true
            }
        }
        try await until("UI intent not queued") { queued }
        expect(!applied && !context.hasChanges && record.playCount == 8 && album.isFavorite,
               "queued user intent performs no setter and creates no pending changes before it owns the lease")
        hold.release(); try await owner.value; try await userEdit.value
        let final = try container(url), finalReader = ModelContext(final)
        let finalRecord = try finalReader.fetch(FetchDescriptor<LocalTrackRecord>()).first { $0.localID == recordID }!
        let finalAlbum = try finalReader.fetch(FetchDescriptor<LocalAlbumRecord>()).first { $0.localID == albumID }!
        expect(finalRecord.playCount == 9 && !finalAlbum.isFavorite,
               "queued same-record and same-album edits persist after the owner releases")
    }

    @MainActor static func requiredRecovery(_ folder: URL) async throws {
        let url = folder.appendingPathComponent("recovery.store")
        let store = try container(url), context = store.mainContext
        context.autosaveEnabled = false
        let record = LocalTrackRecord(matchKey: "recovery")
        record.title = "Durable baseline"; context.insert(record); try context.save()
        let id = record.localID
        var attempts = 0, operationRan = false
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            LibraryPersistence.requireRecovery(in: context) { _ in
                LibraryPersistence.preconditionHasWriteAccess(in: context)
                attempts += 1
                if attempts == 1 { throw FixtureFailure.operation }
            }
        }
        record.title = "Pending user edit"
        do {
            try await LibraryPersistence.write(in: context) { operationRan = true }
            preconditionFailure("Failed recovery admitted a new writer")
        } catch FixtureFailure.operation { }
        expect(attempts == 1 && !operationRan && context.hasChanges && record.title == "Pending user edit",
               "failed receipt recovery blocks the writer and preserves its unsaved baseline")
        let before = try container(url), reader = ModelContext(before)
        expect(try reader.fetch(FetchDescriptor<LocalTrackRecord>()).first { $0.localID == id }!.title == "Durable baseline",
               "failed recovery happens before even the pending baseline is saved")
        try await LibraryPersistence.write(in: context) { operationRan = true; record.playCount = 3 }
        expect(attempts == 2 && operationRan && !context.hasChanges,
               "the next writer retries recovery then saves baseline and applies its operation")
        try await LibraryPersistence.barrier(in: context)
        expect(attempts == 2, "a successful recovery is cleared and not repeated")
        let after = try container(url), finalReader = ModelContext(after)
        let saved = try finalReader.fetch(FetchDescriptor<LocalTrackRecord>()).first { $0.localID == id }!
        expect(saved.title == "Pending user edit" && saved.playCount == 3,
               "new SQLite container preserves the user edit after recovery and subsequent write")
    }

    @MainActor static func baselineSaveFailure(_ folder: URL) async throws {
        let url = folder.appendingPathComponent("read-only-baseline.store")
        let seed = try container(url), seedContext = ModelContext(seed)
        let seeded = LocalTrackRecord(matchKey: "read-only")
        seeded.title = "On disk"; seedContext.insert(seeded); try seedContext.save()
        let readOnly = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [
            ModelConfiguration(url: url, allowsSave: false, cloudKitDatabase: .none)
        ])
        let context = ModelContext(readOnly)
        context.autosaveEnabled = false
        let record = try context.fetch(FetchDescriptor<LocalTrackRecord>()).first!
        record.title = "Pending baseline"
        var operationRan = false, failed = false
        do { try await LibraryPersistence.write(in: context) { operationRan = true } }
        catch { failed = true }
        expect(failed && !operationRan && context.hasChanges && record.title == "Pending baseline",
               "real read-only SQLite baseline save failure leaves pending user data intact and never executes the operation")
        let final = try container(url), reader = ModelContext(final)
        expect(try reader.fetch(FetchDescriptor<LocalTrackRecord>()).first!.title == "On disk",
               "failed baseline save does not change durable data")
    }

    @MainActor static func commitTickets() async throws {
        let revoked = LibraryCommitTicket()
        revoked.revoke()
        do { try revoked.admitCommit(); preconditionFailure("Revoked commit admitted") }
        catch is CancellationError { }
        expect(true, "revocation before admission rejects commit")
        revoked.finish()
        await revoked.waitUntilFinished()

        let admitted = LibraryCommitTicket()
        try admitted.admitCommit()
        admitted.revoke()
        var firstWaiting = false, secondWaiting = false, firstReturned = false, secondReturned = false
        let first = Task { @MainActor in
            firstWaiting = true
            await admitted.waitUntilFinished(); firstReturned = true
        }
        let second = Task { @MainActor in
            secondWaiting = true
            await admitted.waitUntilFinished(); secondReturned = true
        }
        try await until("ticket waiters missing") { firstWaiting && secondWaiting }
        first.cancel()
        await Task.yield()
        expect(!firstReturned && !secondReturned, "post-admission revoke and waiter cancellation still wait for committed handoff")
        admitted.finish(); admitted.finish() // completion is idempotent
        await first.value; await second.value
        expect(firstReturned && secondReturned, "finish resumes all waiters exactly once")
        await admitted.waitUntilFinished()
        do { try admitted.admitCommit(); preconditionFailure("Finished ticket admitted twice") }
        catch is CancellationError { }
        expect(true, "a finished ticket cannot be reused and late waiters complete")

        let authority = LibraryCommitAuthority()
        let qq = authority.ticket(for: "qq"), net = authority.ticket(for: "netease")
        authority.revoke(for: "qq")
        do { try qq.checkActive(); preconditionFailure("Source revoke missed ticket") }
        catch is CancellationError { }
        try net.checkActive()
        expect(true, "account source revocation does not revoke another source ticket")
        var started = false, returned = false
        let logout = Task { @MainActor in
            started = true; await authority.waitForWrites(for: "qq"); returned = true
        }
        try await until("source waiter missing") { started }
        expect(!returned, "logout waits for a revoked operation to finish rollback or handoff")
        qq.finish(); await logout.value
        expect(returned, "finishing source ticket does not wait for another source operation")
        net.finish()

        // Real detached contenders exercise the lock. Both legal linearizations
        // are accepted; a second admission must fail and no waiter may double-resume.
        for _ in 0..<32 {
            let ticket = LibraryCommitTicket(), barrier = TicketStartBarrier()
            let admission = Task.detached { () -> Bool in
                await barrier.arrive()
                do { try ticket.admitCommit(); return true } catch is CancellationError { return false }
            }
            let revocation = Task.detached { await barrier.arrive(); ticket.revoke() }
            _ = try await admission.value; await revocation.value
            do { try ticket.admitCommit(); preconditionFailure("Concurrent ticket admitted twice") }
            catch is CancellationError { }
            ticket.finish(); await ticket.waitUntilFinished()
        }
        expect(true, "32 real concurrent admit/revoke races preserve one-shot admission and completion")
    }

    @MainActor static func baselinePublication(_ folder: URL) async throws {
        let url = folder.appendingPathComponent("baseline-publication.store")
        let store = try container(url), context = store.mainContext
        context.autosaveEnabled = false
        let record = LocalTrackRecord(matchKey: "baseline-publication")
        record.title = "Before"; context.insert(record); try context.save()
        let id = record.localID
        var publishedTitle = "Before", publications = 0
        LibraryPersistence.registerReadPublication(in: context) { _ in
            LibraryPersistence.preconditionHasWriteAccess(in: context)
            let reader = ModelContext(store)
            publishedTitle = try reader.fetch(FetchDescriptor<LocalTrackRecord>()).first { $0.localID == id }!.title
            publications += 1
        }
        record.title = "Pending baseline"
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            expect(publications == 1 && publishedTitle == "Pending baseline" && !context.hasChanges,
                   "a pending baseline is durably saved and published before the next command captures its read base")
        }
        try await LibraryPersistence.barrier(in: context)
        expect(publications == 1, "a clean read baseline is reused without redundant publication")

        var recoveryAttempts = 0, bodyRan = false
        LibraryPersistence.registerReadPublication(in: context) { _ in
            LibraryPersistence.requireRecovery(in: context) { _ in
                LibraryPersistence.preconditionHasWriteAccess(in: context)
                let reader = ModelContext(store)
                publishedTitle = try reader.fetch(FetchDescriptor<LocalTrackRecord>()).first { $0.localID == id }!.title
                recoveryAttempts += 1
            }
            throw FixtureFailure.operation
        }
        record.title = "Saved before failed publication"
        do {
            try await LibraryPersistence.write(in: context) { bodyRan = true }
            preconditionFailure("A failed baseline publication admitted the command")
        } catch FixtureFailure.operation { }
        let reopened = try container(url), reader = ModelContext(reopened)
        expect(!bodyRan && !context.hasChanges && record.title == "Saved before failed publication",
               "baseline publication failure stops the command without rolling back its saved data")
        expect(try reader.fetch(FetchDescriptor<LocalTrackRecord>()).first { $0.localID == id }!.title == record.title,
               "a new SQLite container confirms failed read publication did not undo the baseline save")
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            bodyRan = true
            expect(recoveryAttempts == 1 && publishedTitle == "Saved before failed publication",
                   "the next command recovers the read baseline before deriving an incremental update")
        }
        try await LibraryPersistence.barrier(in: context)
        expect(bodyRan && recoveryAttempts == 1, "successful baseline recovery clears once and the gate remains reusable")
    }

    @MainActor static func publicationContextAndCancellation(_ folder: URL) async throws {
        let store = try container(folder.appendingPathComponent("publication-owner.store"))
        let first = ModelContext(store), second = ModelContext(store)
        first.autosaveEnabled = false; second.autosaveEnabled = false
        first.insert(LocalTrackRecord(matchKey: "first-pending"))
        second.insert(LocalTrackRecord(matchKey: "second-pending"))
        var publishedContexts: [ObjectIdentifier] = []
        LibraryPersistence.registerReadPublication(in: first) { publicationContext in
            publishedContexts.append(ObjectIdentifier(publicationContext))
        }
        // A queued caller registers last, but must not redirect the current
        // owner's pending-change validation to its own still-dirty context.
        LibraryPersistence.registerReadPublication(in: second) { publicationContext in
            LibraryPersistence.preconditionHasWriteAccess(in: publicationContext)
            precondition(!publicationContext.hasChanges)
            publishedContexts.append(ObjectIdentifier(publicationContext))
        }
        try await LibraryPersistence.withExclusiveAccess(in: first) {
            expect(publishedContexts == [ObjectIdentifier(first)] && second.hasChanges,
                   "a later context registration cannot redirect the current owner's baseline publication")
        }
        try await LibraryPersistence.barrier(in: second)
        expect(publishedContexts == [ObjectIdentifier(first), ObjectIdentifier(second)],
               "each context publishes its own saved baseline under the shared container lease")

        let latch = PersistenceLatch()
        var bodyRan = false
        let pending = LocalTrackRecord(matchKey: "cancel-during-publication")
        first.insert(pending)
        LibraryPersistence.registerReadPublication(in: first) { _ in await latch.wait() }
        let command = Task { @MainActor in
            try await LibraryPersistence.withExclusiveAccess(in: first) { bodyRan = true }
        }
        try await until("baseline publication did not suspend") { latch.entered }
        command.cancel(); latch.release()
        try await cancelled(command)
        expect(!bodyRan && !first.hasChanges,
               "cancellation during baseline publication preserves that commit but does not execute the new command")
        let reader = ModelContext(store)
        expect(try reader.fetch(FetchDescriptor<LocalTrackRecord>()).count == 3,
               "all three baseline saves remain durable after context switching and cancellation")
    }

    @MainActor static func recoveryContextHandoff(_ folder: URL) async throws {
        let store = try container(folder.appendingPathComponent("recovery-owner.store"))
        var original: ModelContext? = ModelContext(store)
        let successor = ModelContext(store)
        var recoveredWith: ObjectIdentifier?, recoveries = 0
        try await LibraryPersistence.withExclusiveAccess(in: original!) {
            LibraryPersistence.requireRecovery(in: original!) { recoveryContext in
                LibraryPersistence.preconditionHasWriteAccess(in: recoveryContext)
                recoveredWith = ObjectIdentifier(recoveryContext)
                recoveries += 1
            }
        }
        original = nil
        try await LibraryPersistence.withExclusiveAccess(in: successor) {
            expect(recoveredWith == ObjectIdentifier(successor) && recoveries == 1,
                   "mandatory recovery receives the next lease owner's context even after the original caller is released")
        }
        try await LibraryPersistence.barrier(in: successor)
        expect(recoveries == 1, "recovery is not silently dropped or repeated after a context handoff")
    }

    @MainActor static func containerObservation(_ folder: URL) async throws {
        let store = try container(folder.appendingPathComponent("observation-owner.store"))
        let otherStore = try container(folder.appendingPathComponent("observation-other.store"))
        let screenContext = ModelContext(store), writerContext = ModelContext(store)
        let otherContext = ModelContext(otherStore)
        var received = 0
        let observation = LibraryExternalCommitObservation(context: screenContext) { received += 1 }
        try await LibraryPersistence.withExclusiveAccess(in: writerContext) {
            LibraryPersistence.publishExternalCommit(in: writerContext)
        }
        expect(received == 1, "a cache subscribed through another context receives its container's published commit")
        try await LibraryPersistence.withExclusiveAccess(in: otherContext) {
            LibraryPersistence.publishExternalCommit(in: otherContext)
        }
        expect(received == 1, "a commit in another container does not invalidate this library's cache")
        withExtendedLifetime(observation) {}
    }

    @MainActor static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-write-access-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await gateOrdering(folder)
        try await baselineAndRollback(folder)
        try await requiredRecovery(folder)
        try await baselineSaveFailure(folder)
        try await baselinePublication(folder)
        try await publicationContextAndCancellation(folder)
        try await recoveryContextHandoff(folder)
        try await containerObservation(folder)
        try await commitTickets()
        FileHandle.standardOutput.write(Data("Library persistence checks passed: \(checks) assertions (real SQLite models; deterministic queue gates).\n".utf8))
    }
}
