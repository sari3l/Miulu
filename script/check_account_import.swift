import Foundation
import SwiftData

nonisolated enum ImportProbeFailure: Error { case save }

/// Hooks observe/block the real private executor, never a replacement writer.
nonisolated final class ImportProbeHooks: @unchecked Sendable {
    private let condition = NSCondition()
    private var events: [(LibraryWriteHooks.Event, Bool)] = []
    private var waiting = false, released = false, didHold = false
    func record(_ event: LibraryWriteHooks.Event, _ main: Bool) {
        condition.lock(); events.append((event, main)); condition.unlock()
    }
    func holdOnce() {
        condition.lock()
        if didHold { condition.unlock(); return }
        didHold = true; waiting = true
        while !released { condition.wait() }
        condition.unlock()
    }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
    var isWaiting: Bool { condition.lock(); defer { condition.unlock() }; return waiting }
    func count(_ event: LibraryWriteHooks.Event) -> Int { condition.lock(); defer { condition.unlock() }; return events.filter { $0.0 == event }.count }
    var offMain: Bool { condition.lock(); defer { condition.unlock() }; return !events.isEmpty && events.allSatisfy { !$0.1 } }
    var hooks: LibraryWriteHooks { LibraryWriteHooks(event: { self.record($0, $1) }) }
}

@MainActor final class ImportProbeFixture {
    let url: URL
    let container: ModelContainer
    let context: ModelContext
    init(_ url: URL) throws {
        self.url = url
        container = try Self.open(url)
        context = ModelContext(container); context.autosaveEnabled = false
    }
    static func open(_ url: URL) throws -> ModelContainer {
        try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(url: url, cloudKitDatabase: .none)])
    }
    var snapshot: LibraryReadSnapshot { LibraryReadStore.shared(in: context).snapshot }
    func playlist(_ id: UUID) -> LibraryPlaylistValue { snapshot.playlistsByID[id]! }
    func entries(_ id: UUID) -> [LibraryEntryValue] { playlist(id).orderedEntries(in: snapshot) }
    func seed(_ name: String) async throws -> UUID {
        try await CatalogSearchImporter.write(in: context) { context, _ in
            let playlist = Playlist(source: .qq, providerID: name, name: name, ownership: .account,
                                    ownerAccountID: "qq:one", isEditable: true)
            context.insert(playlist)
            return playlist.localID
        }
    }
    func apply(_ songs: [MusicTrackSnapshot], to id: UUID, hooks: LibraryWriteHooks? = nil,
               progress: (@MainActor (PlaylistSyncProgress) -> Void)? = nil) async throws {
        try await AccountPlaylistImporter.apply(songs, to: playlist(id), in: context, progress: progress, hooks: hooks)
    }
    /// Independent SQLite container: neither the UI value graph nor a cached
    /// ModelContext is accepted as durability evidence.
    func disk() async throws -> LibraryReadSnapshot {
        let container = try Self.open(url), context = ModelContext(container)
        context.autosaveEnabled = false
        try await LibraryReadStore.reload(in: context)
        return LibraryReadStore.shared(in: context).snapshot
    }
    func orphanIDs() throws -> Set<UUID> {
        let reader = ModelContext(try Self.open(url))
        return Set(try reader.fetch(FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.playlist == nil })).filter {
            $0.remoteEntryID?.hasPrefix("elk-account-import:") == true
        }.map(\.localID))
    }
    func providerRowCount() throws -> Int { try ModelContext(Self.open(url)).fetchCount(FetchDescriptor<Track>()) }
}

@main struct AccountImportProbe {
    @MainActor static var checks = 0
    nonisolated static func log(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
    @MainActor static func expect(_ value: Bool, _ message: String) {
        log((value ? "PASS: " : "FAIL: ") + message); precondition(value, message); checks += 1
    }
    @MainActor static func until(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition() {
            precondition(ContinuousClock.now < deadline, message)
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    nonisolated static func song(_ number: Int, source: CatalogSource = .qq, duration: Double = 200) -> MusicTrackSnapshot {
        let artist = MusicArtistSnapshot(source: source, providerID: "artist-\(number % 50)", name: "Artist \(number % 50)")
        let album = MusicAlbumSnapshot(source: source, providerID: "album-\(number % 100)", title: "Album \(number % 100)", artists: [artist])
        return MusicTrackSnapshot(source: source, catalogID: "catalog-\(number)", playbackID: "play-\(number)", providerType: 12,
            title: "Song \(number)", artists: [artist.name], album: album.title, pictureID: nil,
            lyricID: "lyric-\(number)", duration: duration, artistSnapshots: [artist], albumSnapshot: album)
    }
    @MainActor static func contents(_ id: UUID, _ snapshot: LibraryReadSnapshot) -> [LibraryEntryValue] {
        snapshot.playlistsByID[id]!.orderedEntries(in: snapshot)
    }

    @MainActor static func importSemantics(_ folder: URL) async throws {
        let fixture = try ImportProbeFixture(folder.appendingPathComponent("import.sqlite"))
        let id = try await fixture.seed("account")
        let songs = (0..<1000).map { song($0) }, observations = ImportProbeHooks()
        var progress: [PlaylistSyncProgress] = []
        var ticks = 0
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(2)) } catch { return }
                ticks += 1
            }
        }
        let importStarted = ContinuousClock.now
        try await fixture.apply(songs, to: id, hooks: observations.hooks, progress: { progress.append($0) })
        let importDuration = ContinuousClock.now - importStarted
        heartbeat.cancel(); await heartbeat.value
        let imported = fixture.entries(id), first = fixture.snapshot
        expect(imported.count == 1000 && fixture.playlist(id).remoteTrackCount == 1000, "1000 imported members are published only as complete DTO graph")
        expect(imported.enumerated().allSatisfy { $0.offset == $0.element.position && $0.element.playlistID == id }, "positions and target membership preserve provider order")
        let providerRows = try fixture.providerRowCount()
        expect(first.tracks.count == 1000 && providerRows == 0, "import creates canonical records without persistent provider projections")
        expect(observations.offMain && observations.count(.saved) == 1 && observations.count(.beforeSave) == 1, "actual engine and save run off MainActor and commit exactly once")
        expect(ticks > 0, "MainActor remains schedulable during real background import (not a benchmark)")
        expect(Set(progress.map { String(describing: $0.phase) }).count == 4 && progress.last?.phase == .saving, "real validation/identity/member/save phases reach progress consumer")
        for phase in [PlaylistSyncProgress.Phase.validating, .organizingTracks, .preparingEntries] {
            let values = progress.filter { $0.phase == phase }
            expect(values.last?.completed == values.last?.total && zip(values, values.dropFirst()).allSatisfy { $0.completed <= $1.completed }, "phase \(phase) has monotonic actual counts and completes")
        }
        let seconds = Double(importDuration.components.seconds) + Double(importDuration.components.attoseconds) / 1e18
        expect(progress.count <= 64 + Int(seconds * 10), "progress obeys count/time throttling rather than publishing per model")
        let disk = try await fixture.disk()
        expect(contents(id, disk) == imported && disk.tracks.count == 1000, "independent container sees the complete committed membership and metadata")

        try await fixture.apply(Array(songs.reversed()) + [songs[0]], to: id)
        expect(fixture.entries(id).map(\.localID) == Array(imported.map(\.localID).reversed()), "reorder reuses every entry UUID and drops duplicate endpoint")
        expect(fixture.entries(id).map(\.recordingID) == Array(imported.map(\.recordingID).reversed()), "reorder preserves canonical record UUIDs")
        let repairID = try await fixture.seed("reference-repair")
        try await fixture.apply(Array(songs.prefix(3)), to: repairID)
        let repairEntries = fixture.entries(repairID), repairIDs = repairEntries.map(\.localID)
        let references = songs.prefix(3).map { $0.providerReferences[0] }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let preservedBytes = try encoder.encode(references[2])
        try await CatalogSearchImporter.write(in: fixture.context) { context, engine in
            for (offset, entryID) in repairIDs.enumerated() {
                let entry = try context.fetch(FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.localID == entryID })).first!
                engine.capture(entry)
                entry.providerReferenceData = offset == 0 ? nil : offset == 1 ? Data("invalid JSON".utf8) : preservedBytes
            }
        }
        try await fixture.apply(Array(songs.prefix(3)), to: repairID)
        expect(fixture.entries(repairID).map(\.localID) == repairIDs && fixture.entries(repairID).compactMap(\.providerReference) == references,
               "missing/invalid endpoint JSON repaired while UUIDs and full endpoint semantics survive")
        let rawReader = ModelContext(try ImportProbeFixture.open(fixture.url)), thirdID = repairIDs[2]
        let actualBytes = try rawReader.fetch(FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.localID == thirdID })).first!.providerReferenceData
        expect(actualBytes == preservedBytes, "semantically equal formatted endpoint bytes are reused")

        let localIDs = try await CatalogSearchImporter.write(in: fixture.context) { context, engine -> (UUID, UUID) in
            let crossSource = try engine.track(song(0, source: .netease), in: context)
            crossSource.playCount = 7
            let favorite = Playlist(source: .mock, providerID: "favorite", name: "Favorite", kind: .favorites)
            context.insert(favorite)
            let entry = PlaylistEntry(position: 0, playlist: favorite)
            entry.record = crossSource; entry.providerReferenceData = try JSONEncoder().encode(song(0, source: .netease).providerReferences[0])
            context.insert(entry)
            let added = try engine.track(song(2000), in: context)
            try engine.link(song(9999, source: .netease).providerReferences, to: added)
            let discovered = try engine.track(song(9999, source: .netease), in: context)
            guard added === discovered else { throw ImportProbeFailure.save }
            return (crossSource.localID, favorite.localID)
        }
        try await fixture.apply(Array(songs.prefix(10)), to: id)
        let sharedID = fixture.snapshot.resolve(.track, id: localIDs.0)!
        expect(fixture.snapshot.tracksByID[sharedID]?.playCount == 7 && fixture.snapshot.tracksByID[sharedID]?.isFavorite == true,
               "cross-source reconciliation and remote trimming preserve local favorite/history")
        expect(fixture.entries(localIDs.1).first?.recordingID == sharedID && fixture.entries(id).first?.recordingID == sharedID,
               "account and local favorites retain shared canonical identity")
        expect(fixture.snapshot.tracksByID[sharedID]?.providerReferences.contains { $0.id.source == .netease } == true,
               "cross-source provider mapping survives import refresh")

        let baseline = fixture.entries(id), baselineTracks = Set(fixture.snapshot.tracksByID.keys)
        let baselinePlaylist = fixture.playlist(id)
        do {
            try await fixture.apply((7000..<7010).map { song($0) }, to: id, hooks: .init(beforeSave: { throw ImportProbeFailure.save }))
            preconditionFailure("Save failure swallowed")
        } catch ImportProbeFailure.save { }
        let failedDisk = try await fixture.disk()
        expect(fixture.entries(id) == baseline && contents(id, failedDisk) == baseline, "failed final save preserves complete old membership in DTO and new container")
        let failedOrphans = try fixture.orphanIDs()
        expect(failedDisk.playlistsByID[id] == baselinePlaylist, "failed save preserves playlist count, sync date and all header values")
        expect(Set(failedDisk.tracksByID.keys) == baselineTracks && failedOrphans.isEmpty, "failed save rolls back ALL new metadata and staging rows, not just membership")
        expect(failedDisk.tracksByID[sharedID]?.playCount == 7 && failedDisk.tracksByID[sharedID]?.isFavorite == true, "rollback preserves unrelated user history/favorites")
        do {
            try await fixture.apply([song(0, source: .netease)], to: id)
            preconditionFailure("Mixed-source import accepted")
        } catch CatalogSearchImporter.ImportError.mismatchedSource { }
        let invalidDisk = try await fixture.disk()
        expect(fixture.entries(id) == baseline && contents(id, invalidDisk) == baseline, "invalid source response never replaces prior membership")
        let malformed = MusicTrackSnapshot(source: .qq, catalogID: "malformed", playbackID: "malformed", title: "Malformed", artists: ["Bad"],
            album: "", pictureID: nil, lyricID: nil, duration: 1, artistSnapshots: [MusicArtistSnapshot(source: .netease, providerID: "bad", name: "Bad")])
        do { try await fixture.apply([malformed], to: id); preconditionFailure("Mixed artist source accepted") }
        catch CatalogSearchImporter.ImportError.mismatchedSource { }
        expect(contents(id, try await fixture.disk()) == baseline, "nested source validation is atomic")

        let cancelGate = ImportProbeHooks()
        let cancelling = Task { @MainActor in
            try await fixture.apply((3000..<4000).map { song($0) }, to: id,
                hooks: .init(event: { event, main in cancelGate.record(event, main); if event == .identityWork { cancelGate.holdOnce() } }))
        }
        try await until("Identity work gate") { cancelGate.isWaiting }
        let preCancelDisk = try await fixture.disk(), preCancelOrphans = try fixture.orphanIDs()
        expect(contents(id, preCancelDisk) == baseline && preCancelOrphans.isEmpty, "uncommitted identity work exposes neither partial members nor durable staging")
        cancelling.cancel(); cancelGate.release()
        do { try await cancelling.value; preconditionFailure("Precommit cancellation saved") } catch is CancellationError { }
        let cancelledDisk = try await fixture.disk(), cancelledOrphans = try fixture.orphanIDs()
        expect(contents(id, cancelledDisk) == baseline && cancelledOrphans.isEmpty, "cancellation before commit rolls back the complete private transaction")
        expect(cancelGate.count(.saved) == 0 && cancelGate.count(.rolledBack) == 1, "real cancelled writer performs one rollback and zero saves")
        log("PASS: canonical import, ordering, endpoint repair, identity/history, rollback and cancellation group")
    }

    @MainActor static func atomicVisibilityAndRecovery(_ folder: URL) async throws {
        let fixture = try ImportProbeFixture(folder.appendingPathComponent("atomic.sqlite"))
        let id = try await fixture.seed("visible")
        try await fixture.apply([song(0), song(1)], to: id)
        let visibleEntryID = fixture.entries(id)[0].localID
        let orphans = try await CatalogSearchImporter.write(in: fixture.context) { context, engine -> (Set<UUID>, UUID) in
            let visible = try context.fetch(FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.localID == visibleEntryID })).first!
            engine.capture(visible)
            visible.remoteEntryID = "elk-account-import:visible-membership"
            var staging = Set<UUID>()
            for index in 0..<2048 {
                let entry = PlaylistEntry(position: index, remoteEntryID: "elk-account-import:old-process")
                context.insert(entry); staging.insert(entry.localID)
            }
            let unrelated = PlaylistEntry(position: 0, remoteEntryID: "provider-orphan")
            context.insert(unrelated)
            return (staging, unrelated.localID)
        }
        let original = fixture.entries(id)
        let gate = ImportProbeHooks()
        let importing = Task { @MainActor in
            try await fixture.apply((0..<1000).map { song($0) }, to: id,
                hooks: .init(event: { gate.record($0, $1) }, beforeSave: { gate.holdOnce() }))
        }
        try await until("Final save gate") { gate.isWaiting }
        let oldDisk = try await fixture.disk()
        expect(contents(id, oldDisk) == original && oldDisk.tracks.count == 2, "at final save boundary new container still sees old members AND old metadata")
        let preSaveOrphans = try fixture.orphanIDs()
        expect(fixture.entries(id) == original && preSaveOrphans == orphans.0, "UI values remain old and only legacy orphans are durable before commit")
        let cleanupHooks = ImportProbeHooks()
        let cleanup = Task { @MainActor in
            try await AccountPlaylistImporter.discardAbandonedEntries(in: fixture.context, hooks: cleanupHooks.hooks)
        }
        // A MainActor turn gives the queued production cleanup a chance to
        // acquire; the still-held container permit must keep its worker out.
        await Task.yield()
        expect(cleanupHooks.count(.entry) == 0, "recovery cannot enter a writer while an import owns the container permit")
        importing.cancel()
        gate.release()
        try await importing.value
        expect(fixture.entries(id).count == 1000 && gate.count(.saved) == 1, "cancellation after commit admission still returns and publishes the successful commit")
        try await cleanup.value
        let recoveredDisk = try await fixture.disk()
        let recoveredOrphans = try fixture.orphanIDs()
        expect(contents(id, recoveredDisk).count == 1000 && recoveredOrphans.isEmpty, "queued recovery runs after receipt publication and preserves imported members")
        expect(cleanupHooks.count(.saved) == 1 && cleanupHooks.offMain, "2048 legacy orphan cleanup is one real off-main save")
        expect(recoveredDisk.entriesByID[visibleEntryID]?.remoteEntryID == "elk-account-import:visible-membership",
               "recovery never deletes a visible membership even if its marker has the staging prefix")
        let orphanReader = ModelContext(try ImportProbeFixture.open(fixture.url)), unrelatedID = orphans.1
        expect(try orphanReader.fetch(FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.localID == unrelatedID })).count == 1,
               "recovery prefix check preserves unrelated orphan")

        let retryIDs = try await CatalogSearchImporter.write(in: fixture.context) { context, _ -> Set<UUID> in
            var ids = Set<UUID>()
            for index in 0..<32 {
                let entry = PlaylistEntry(position: index, remoteEntryID: "elk-account-import:failed-cleanup")
                context.insert(entry); ids.insert(entry.localID)
            }
            return ids
        }
        // Compatibility baseline: an existing unsaved edit predates the scope.
        // It must be saved independently of the owned cleanup's failure.
        let targetID = id
        let pending = try fixture.context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.localID == targetID })).first!
        pending.name = "Pre-scope edit"
        do {
            try await AccountPlaylistImporter.discardAbandonedEntries(in: fixture.context,
                hooks: .init(beforeSave: { throw ImportProbeFailure.save }))
            preconditionFailure("Failed recovery saved")
        } catch ImportProbeFailure.save { }
        expect(try fixture.orphanIDs() == retryIDs, "failed cleanup preserves ALL legacy orphan UUIDs for retry")
        let baselineDisk = try await fixture.disk()
        expect(!fixture.context.hasChanges && baselineDisk.playlistsByID[id]?.name == "Pre-scope edit",
               "cleanup failure does not roll back the pre-scope user baseline")
        try await AccountPlaylistImporter.discardAbandonedEntries(in: fixture.context)
        expect(try fixture.orphanIDs().isEmpty, "later cleanup atomically retries durable orphan rows")

        let cancelledIDs = try await CatalogSearchImporter.write(in: fixture.context) { context, _ -> Set<UUID> in
            var ids = Set<UUID>()
            for index in 0..<1000 {
                let entry = PlaylistEntry(position: index, remoteEntryID: "elk-account-import:cancelled-cleanup")
                context.insert(entry); ids.insert(entry.localID)
            }
            return ids
        }
        let cancelGate = ImportProbeHooks()
        let cancelling = Task { @MainActor in
            try await AccountPlaylistImporter.discardAbandonedEntries(in: fixture.context,
                hooks: .init(event: { event, main in cancelGate.record(event, main); if event == .identityWork { cancelGate.holdOnce() } }))
        }
        try await until("Recovery pre-admission gate") { cancelGate.isWaiting }
        cancelling.cancel(); cancelGate.release()
        do { try await cancelling.value; preconditionFailure("Cancelled precommit recovery saved") } catch is CancellationError { }
        expect(try fixture.orphanIDs() == cancelledIDs, "recovery cancelled before admission leaves all rows durable, never a partial 64-row prefix")
        let reopened = try ImportProbeFixture(fixture.url)
        try await AccountPlaylistImporter.discardAbandonedEntries(in: reopened.context)
        expect(try reopened.orphanIDs().isEmpty, "new container resumes legacy cleanup after cancellation")
        expect(contents(id, try await reopened.disk()).count == 1000, "cleanup restart retains the full visible account playlist")
        log("PASS: single-transaction visibility, post-admission cancellation, queued recovery, failed retry and restart group")
    }

    @MainActor static func scheduling(_ folder: URL) async throws {
        let one = try ImportProbeFixture(folder.appendingPathComponent("owner-one.sqlite"))
        let two = try ImportProbeFixture(folder.appendingPathComponent("owner-two.sqlite"))
        var attempts = 0
        let recovery = AccountPlaylistRecovery { _ in attempts += 1; if attempts == 1 { throw ImportProbeFailure.save } }
        for _ in 0..<10 { recovery.schedule(in: one.context) }
        expect(attempts == 0, "recovery owner never executes cleanup synchronously")
        try await until("Initial scheduled recovery") { attempts == 1 }
        // Await a later MainActor turn, allowing the owner to record failure.
        await Task.yield()
        recovery.schedule(in: one.context)
        try await until("Recovery retry") { attempts == 2 }
        await Task.yield()
        for _ in 0..<10 { recovery.schedule(in: one.context) }
        await Task.yield()
        expect(attempts == 2, "failed cleanup retries once and successful context is not rescanned")
        var oldGate: CheckedContinuation<Void, Never>?, newGate: CheckedContinuation<Void, Never>?
        var oldCalls = 0, newCalls = 0
        let switching = AccountPlaylistRecovery { context in
            if context === one.context { oldCalls += 1; await withCheckedContinuation { oldGate = $0 } }
            else { newCalls += 1; await withCheckedContinuation { newGate = $0 } }
        }
        switching.schedule(in: one.context)
        try await until("Old recovery owner gate") { oldGate != nil }
        switching.schedule(in: two.context)
        try await until("New recovery owner gate") { newGate != nil }
        oldGate?.resume(); oldGate = nil
        await Task.yield()
        switching.schedule(in: two.context)
        expect(oldCalls == 1 && newCalls == 1, "late old owner cannot remove or duplicate the replacement cleanup")
        newGate?.resume(); newGate = nil
        await Task.yield()
        switching.schedule(in: two.context)
        await Task.yield()
        expect(newCalls == 1, "only current cleanup completion marks its context finished")
    }

    @MainActor static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-account-import-dto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await importSemantics(folder)
        try await atomicVisibilityAndRecovery(folder)
        try await scheduling(folder)
        log("PASS: account import \(checks) assertions; actual production importer/worker/read store; SQLite durability")
    }
}
