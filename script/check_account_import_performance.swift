import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}

// The script adds timing calls around unchanged production statements. Models,
// relationship assignments, importer, identity store and save are real SwiftData.
@MainActor enum ImportPhaseMetrics {
    static var phase: String?
    static var last = ContinuousClock.now
    static var phases: [(String, Double)] = []
    static var relationshipAssignments = 0
    static var relationshipMilliseconds = 0.0
    static var referenceWrites = 0
    static func milliseconds(_ value: Duration) -> Double {
        Double(value.components.seconds) * 1000 + Double(value.components.attoseconds) / 1e15
    }
    static func reset() {
        phase = nil; phases = []; relationshipAssignments = 0
        relationshipMilliseconds = 0; referenceWrites = 0
    }
    static func mark(_ next: String) {
        let now = ContinuousClock.now
        if let phase { phases.append((phase, milliseconds(now - last))) }
        phase = next; last = now
    }
    static func assignRelationship(_ action: () -> Void) {
        relationshipAssignments += 1
        let start = ContinuousClock.now
        action()
        relationshipMilliseconds += milliseconds(ContinuousClock.now - start)
    }
}

@main @MainActor struct AccountImportPerformanceProbe {
    static func report(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }
    static func require(_ condition: Bool, _ message: String) {
        report("\(condition ? "PASS" : "FAIL") \(message)")
        precondition(condition, message)
    }
    static func snapshot(_ number: Int, changed: Bool = false) -> MusicTrackSnapshot {
        let artist = MusicArtistSnapshot(source: .qq, providerID: "artist-\(number % 50)", name: "Artist \(number % 50)")
        let album = MusicAlbumSnapshot(source: .qq, providerID: "album-\(number % 100)", title: "Album \(number % 100)", artists: [artist])
        return MusicTrackSnapshot(source: .qq, catalogID: "track-\(number)", playbackID: "track-\(number)",
                                  providerType: changed ? 12 : 0, title: changed ? "Updated Song \(number)" : "Song \(number)",
                                  artists: [artist.name], album: album.title, pictureID: nil,
                                  lyricID: changed ? "lyric-\(number)" : nil, duration: changed ? 230 : 200,
                                  artistSnapshots: [artist], albumSnapshot: album)
    }
    static func counts(_ models: [any PersistentModel]) -> String {
        Dictionary(grouping: models, by: { String(describing: type(of: $0)) })
            .sorted { $0.key < $1.key }.map { "\($0.key):\($0.value.count)" }.joined(separator: ",")
    }
    static func measure(_ label: String, songs: [MusicTrackSnapshot], playlist: Playlist,
                        context: ModelContext, rejectCommit: Bool = false) async throws {
        var ticks = 0, maximumGap = Duration.zero
        let heartbeat = Task { @MainActor in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(1)) } catch { break }
                let now = ContinuousClock.now
                maximumGap = max(maximumGap, now - last)
                last = now; ticks += 1
            }
        }
        await Task.yield()
        var saveMilliseconds = 0.0, saveCalls = 0
        var changedRows = "", insertedRows = "", deletedRows = ""
        ImportPhaseMetrics.reset()
        let started = ContinuousClock.now
        var caught: Error?
        do {
            try await AccountPlaylistImporter.apply(songs, to: playlist, in: context, commitSave: {
                saveCalls += 1
                changedRows = counts($0.changedModelsArray)
                insertedRows = counts($0.insertedModelsArray)
                deletedRows = counts($0.deletedModelsArray)
                if rejectCommit { throw CancellationError() }
                let saveStart = ContinuousClock.now
                try $0.save()
                saveMilliseconds = ImportPhaseMetrics.milliseconds(ContinuousClock.now - saveStart)
            })
        } catch { caught = error }
        ImportPhaseMetrics.mark("complete")
        let elapsed = ImportPhaseMetrics.milliseconds(ContinuousClock.now - started)
        try await Task.sleep(for: .milliseconds(1))
        heartbeat.cancel(); await heartbeat.value
        report(String(format: "MEASURE %@ count=%d total_ms=%.2f max_main_gap_ms=%.2f heartbeat=%d final_save_ms=%.2f save_calls=%d relationship_assignments=%d relationship_ms=%.2f reference_writes=%d",
                      label, songs.count, elapsed, ImportPhaseMetrics.milliseconds(maximumGap), ticks,
                      saveMilliseconds, saveCalls, ImportPhaseMetrics.relationshipAssignments,
                      ImportPhaseMetrics.relationshipMilliseconds, ImportPhaseMetrics.referenceWrites))
        for (phase, milliseconds) in ImportPhaseMetrics.phases {
            report(String(format: "PHASE %@ %@ %.2f ms", label, phase, milliseconds))
        }
        report("ROWS \(label) changed=[\(changedRows)] inserted=[\(insertedRows)] deleted=[\(deletedRows)]")
        if rejectCommit { require(caught is CancellationError, "\(label) session-invalid commit rejected") }
        else if let caught { throw caught }
    }

    static func scenario(count: Int, root: URL) async throws {
        let url = root.appendingPathComponent("import-\(count)-\(UUID().uuidString).store")
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(url: url, cloudKitDatabase: .none)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let playlist = Playlist(source: .qq, providerID: "performance", name: "Performance", ownership: .account, ownerAccountID: "qq:user")
        context.insert(playlist); try context.save()
        let songs = (0..<count).map { snapshot($0) }
        try await measure("\(count)-first", songs: songs, playlist: playlist, context: context)
        let identities = playlist.orderedEntries.map(\.localID)
        let records = playlist.orderedEntries.map { $0.record!.localID }
        require(identities.count == count && playlist.remoteTrackCount == count, "\(count) first import complete")
        try await measure("\(count)-unchanged-warm", songs: songs, playlist: playlist, context: context)
        require(playlist.orderedEntries.map(\.localID) == identities, "\(count) unchanged warm entry identity retained")

        let cold = ModelContext(container)
        cold.autosaveEnabled = false
        let fetched = try cold.fetch(FetchDescriptor<Playlist>()).first { $0.localID == playlist.localID }!
        // Do not read this context's relationship before starting the timer.
        try await measure("\(count)-unchanged-cold", songs: songs, playlist: fetched, context: cold)
        require(fetched.orderedEntries.map(\.localID) == identities && fetched.orderedEntries.map { $0.record!.localID } == records,
                "\(count) cold refresh preserves entry and record identity")
        let sparse = (0..<count).map { snapshot($0, changed: $0.isMultiple(of: 100)) }
        try await measure("\(count)-one-percent-update", songs: sparse, playlist: fetched, context: cold)
        let changed = fetched.orderedEntries.filter { $0.record!.title.hasPrefix("Updated") }
        require(changed.count == (count + 99) / 100 && changed.allSatisfy { $0.record!.duration == 230 && $0.resolvedProviderReference?.providerType == 12 && $0.resolvedProviderReference?.lyricID != nil },
                "\(count) sparse metadata/duration/providerType/lyric updates retained")
        require(fetched.orderedEntries.map(\.localID) == identities, "\(count) sparse update retains membership UUIDs")
        try await measure("\(count)-reorder", songs: Array(sparse.reversed()), playlist: fetched, context: cold)
        require(fetched.orderedEntries.map(\.localID) == identities.reversed(), "\(count) provider reorder updates positions without replacing entries")

        if count == 1000 {
            let savedMembership = fetched.orderedEntries.map(\.localID)
            try await measure("\(count)-session-expiry", songs: (count..<(count + 64)).map { snapshot($0) },
                              playlist: fetched, context: cold, rejectCommit: true)
            let reader = ModelContext(container)
            let persisted = try reader.fetch(FetchDescriptor<Playlist>()).first { $0.localID == fetched.localID }!
            require(fetched.orderedEntries.map(\.localID) == savedMembership && persisted.orderedEntries.map(\.localID) == savedMembership,
                    "session invalidation at final callback preserves complete memory/disk membership")
            let orphans = try reader.fetch(FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.playlist == nil }))
            require(!orphans.contains { $0.remoteEntryID?.hasPrefix("elk-account-import:") == true }, "rejected commit removes all invisible staging rows")
        }
        try inspectMembershipReads(container: container, playlistID: fetched.localID,
                                   expected: AccountPlaylistImporter.membershipVersion(of: fetched))
        if count == 1000 {
            try pendingMembershipVersions(container: container, playlistID: fetched.localID)
            let deletedID = fetched.localID
            ImportPhaseMetrics.reset()
            var finished = false
            let obsolete = Task { @MainActor in
                defer { finished = true }
                try await AccountPlaylistImporter.apply(sparse, to: fetched, in: cold)
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while ImportPhaseMetrics.phase != "reuse references" && !finished && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            require(ImportPhaseMetrics.phase == "reuse references" && !finished, "observe live importer reference preparation")
            cold.delete(fetched)
            try cold.save()
            do { try await obsolete.value; require(false, "deleted playlist import must stop") }
            catch is CancellationError { report("PASS deleted/saved playlist interrupts reference preparation safely") }
            let reader = ModelContext(container)
            let playlists = try reader.fetch(FetchDescriptor<Playlist>())
            require(!playlists.contains { $0.localID == deletedID }, "late reference preparation never recreates deleted playlist")
        }
    }

    static func pendingMembershipVersions(container: ModelContainer, playlistID: UUID) throws {
        let setup = ModelContext(container)
        setup.autosaveEnabled = false
        let other = Playlist(source: .qq, providerID: "pending-other", name: "Pending other", ownership: .account)
        let outside = PlaylistEntry(position: 0, playlist: other)
        setup.insert(other); setup.insert(outside); try setup.save()
        let otherID = other.localID
        for scenario in ["insert", "delete", "move-out", "move-in", "position", "reorder", "mixed", "cold-position", "cold-move-out"] {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let playlists = try context.fetch(FetchDescriptor<Playlist>())
            let target = playlists.first { $0.localID == playlistID }!
            let destination = playlists.first { $0.localID == otherID }!
            let entries: [PlaylistEntry]
            if scenario.hasPrefix("cold-") {
                var descriptor = FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.playlist?.localID == playlistID })
                descriptor.fetchLimit = 2
                entries = try context.fetch(descriptor)
            } else { entries = target.orderedEntries }
            switch scenario {
            case "insert": context.insert(PlaylistEntry(position: 1200, playlist: target))
            case "delete": context.delete(entries[0])
            case "move-out", "cold-move-out": entries[0].playlist = destination
            case "move-in": destination.entries[0].playlist = target
            case "position", "cold-position": entries[0].position = 1200
            case "reorder": entries[0].position = 1; entries[1].position = 0
            default:
                context.delete(entries[0]); entries[1].position = 1200
                entries[2].playlist = destination
                context.insert(PlaylistEntry(position: 1300, playlist: target))
            }
            require(context.hasChanges, "\(scenario) fixture remains unsaved")
            for playlist in [target, destination] {
                let started = ContinuousClock.now
                let actual = Dictionary(try AccountPlaylistImporter.membershipValues(of: playlist, in: context), uniquingKeysWith: { first, _ in first })
                let duration = ImportPhaseMetrics.milliseconds(ContinuousClock.now - started)
                let expected = AccountPlaylistImporter.membershipVersion(of: playlist)
                require(actual == expected, "pending \(scenario) scalar version matches relationship for \(playlist.providerID)")
                if scenario.hasPrefix("cold-"), playlist === target {
                    report(String(format: "PENDING_READ %@ count=%d total_ms=%.2f", scenario, actual.count, duration))
                }
            }
            context.rollback()
        }
    }

    static func inspectMembershipReads(container: ModelContainer, playlistID: UUID,
                                       expected: [UUID: Int]) throws {
        for strategy in ["relationship", "scalar-fetch", "identifiers"] {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let playlist = try context.fetch(FetchDescriptor<Playlist>()).first { $0.localID == playlistID }!
            let start = ContinuousClock.now
            var descriptor = FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.playlist?.localID == playlistID })
            switch strategy {
            case "relationship":
                let version = AccountPlaylistImporter.membershipVersion(of: playlist)
                require(version == expected, "cold relationship version is authoritative")
            case "scalar-fetch":
                descriptor.propertiesToFetch = [\.localID, \.position]
                let entries = try context.fetch(descriptor)
                let version = Dictionary(entries.map { ($0.localID, $0.position) }, uniquingKeysWith: { first, _ in first })
                require(version == expected, "cold scalar fetch exactly matches membership and positions")
            default:
                let identities = try context.fetchIdentifiers(descriptor)
                require(identities.count == expected.count, "cold identifier fetch includes all membership rows")
            }
            report(String(format: "COLD_READ %@ count=%d total_ms=%.2f", strategy, expected.count,
                          ImportPhaseMetrics.milliseconds(ContinuousClock.now - start)))
        }
    }
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sizes = CommandLine.arguments[2].split(separator: ",").compactMap { Int($0) }
        for size in sizes { try await scenario(count: size, root: root) }
    }
}
