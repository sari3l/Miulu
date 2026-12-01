import Foundation
import SwiftData

// Only OS effects and remote endpoints are fake. The full production Publisher,
// durable widget store, read store, transaction writer and identity engine run.
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}
@MainActor final class WidgetCenter {
    static let shared = WidgetCenter()
    func reloadTimelines(ofKind _: String) {}
}
actor MiuluWidgetArtworkCache {
    static func prepare(reference: String, store: MiuluWidgetSnapshotStore) async -> String? { nil }
    static func prune(store: MiuluWidgetSnapshotStore, keeping names: Set<String>) async {}
}
@MainActor struct HomeFeaturedRecommendation {
    enum Content {
        case playlist(LibraryPlaylistValue), album(Album), track(Track), remotePlaylist(MusicPlaylistSnapshot)
        case trackQueue(source: CatalogSource, tracks: [Track])
    }
    let id: String
    let title: String
    let subtitle: String
    let artworkURL: String?
    let content: Content
}
nonisolated struct MusicCatalogService: Sendable {
    let values: [MusicTrackSnapshot]
    func albumTracks(for id: CatalogEntityID) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        .init(items: values, page: 1, pageSize: values.count, totalCount: values.count, hasMore: false)
    }
}
actor FixturePlaylistService {
    let values: [MusicTrackSnapshot]
    init(values: [MusicTrackSnapshot]) { self.values = values }
    func playlistTracks(id: String) async throws -> [MusicTrackSnapshot] { values }
}
nonisolated struct MusicSourceRegistry: Sendable {
    let service: FixturePlaylistService
    func accountPlaylistService(for source: CatalogSource) -> FixturePlaylistService? { service }
}
@MainActor enum FixtureWrites {
    static func run<Value: Sendable>(in context: ModelContext,
        _ command: @escaping @Sendable (ModelContext, LocalEntityEngine) throws -> Value) async throws -> Value {
        try await CatalogSearchImporter.write(in: context, command)
    }
}
@MainActor final class LibraryCollectionStore {
    nonisolated enum CollectionError: Error { case missingTrack }
    var refreshes = 0
    let refreshTrackID: UUID
    init(refreshTrackID: UUID) { self.refreshTrackID = refreshTrackID }
    func recentPlaylist(in context: ModelContext) async throws -> LibraryPlaylistValue {
        LibraryReadStore.shared(in: context).snapshot.playlists.first!
    }
    func refreshAccountPlaylist(_ playlist: LibraryPlaylistValue, context: ModelContext, forceRefresh: Bool) async throws {
        refreshes += 1
        let id = playlist.localID, trackID = refreshTrackID
        try await FixtureWrites.run(in: context) { context, _ in
            let value = try context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.localID == id })).first!
            value.lastSyncedAt = .now
            if value.providerID == "dangling" {
                let record = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == trackID })).first!
                let row = PlaylistEntry(position: 1, playlist: value)
                row.record = record
                context.insert(row)
            }
        }
    }
}
nonisolated struct WidgetFixtureIDs: Sendable {
    let playlist: UUID
    let album: UUID
    let dangling: UUID
    let records: [UUID]
    let retiredAlbum: UUID
}

@main @MainActor struct WidgetPlaybackChecks {
    static func main() async throws {
        var assertions = 0
        func check(_ value: @autoclosure () -> Bool, _ description: String) {
            precondition(value(), description)
            assertions += 1
            FileHandle.standardOutput.write(Data("PASS \(description)\n".utf8))
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widget-playback-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = Schema(MiuluSchema.models), databaseURL = folder.appendingPathComponent("library.store")
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: databaseURL)])
        let context = ModelContext(container)
        LibraryPersistence.configure(context)
        let remote: [MusicTrackSnapshot] = (0..<1000).map { index in
            MusicTrackSnapshot(source: .qq, catalogID: "\(index)", playbackID: "\(index)",
                title: "Song \(index)", artists: ["Artist"], album: "Album", pictureID: nil, lyricID: "\(index)", duration: 240)
        }
        let ids = try await FixtureWrites.run(in: context) { context, engine in
            let playlist = Playlist(source: .qq, providerID: "saved", name: "Saved", ownership: .account)
            playlist.lastSyncedAt = .now
            let album = LocalAlbumRecord(matchKey: "album")
            album.title = "Album"
            context.insert(playlist); context.insert(album)
            var recordIDs: [UUID] = []
            for (index, value) in remote.enumerated() {
                let record = LocalTrackRecord(matchKey: "record-\(index)")
                record.title = value.title; record.artistNames = value.artists; record.duration = value.duration
                record.album = album; record.albumName = "Album"; record.trackNumber = 1000 - index
                record.addedAt = Date(timeIntervalSince1970: 100 + Double(index))
                record.providerReferencesData = try JSONEncoder().encode(value.providerReferences)
                let entry = PlaylistEntry(position: index, playlist: playlist)
                entry.record = record
                context.insert(entry)
                recordIDs.append(record.localID)
            }
            let dangling = Playlist(source: .qq, providerID: "dangling", name: "Dangling", ownership: .account)
            dangling.lastSyncedAt = .now
            context.insert(PlaylistEntry(position: 0, playlist: dangling))
            let obsoleteAlbum = LocalAlbumRecord(matchKey: "obsolete-album")
            context.insert(obsoleteAlbum)
            let retiredID = obsoleteAlbum.localID
            try engine.recordAlias(.album, from: retiredID, to: album.localID, in: context)
            context.delete(obsoleteAlbum)
            return WidgetFixtureIDs(playlist: playlist.localID, album: album.localID, dangling: dangling.localID,
                                    records: recordIDs, retiredAlbum: retiredID)
        }
        let initialRead = LibraryReadStore.shared(in: context).snapshot
        check(initialRead.tracks.count == 1000 && initialRead.entries.count == 1001,
              "real private writer publishes the complete thousand-song fixture")
        let initialTrackCount = try context.fetchCount(FetchDescriptor<Track>())
        let store = MiuluWidgetSnapshotStore(directory: folder.appendingPathComponent("widget"))
        func item(_ id: String, _ playback: MiuluWidgetPlayback) -> MiuluWidgetItem {
            .init(id: id, title: id, subtitle: "fixture", playback: playback)
        }
        let one = try JSONEncoder().encode([remote[0]])
        let explicitRemote = MusicTrackSnapshot(source: .qq, catalogID: "remote-only", playbackID: "remote-only",
            title: "Remote only", artists: ["Remote"], album: "Remote", pictureID: nil, lyricID: nil, duration: 60)
        let remoteData = try JSONEncoder().encode([explicitRemote])
        let explicitMock = MusicTrackSnapshot(source: .mock, catalogID: "mock", playbackID: "mock",
            title: "Mock", artists: [], album: "", pictureID: nil, lyricID: nil, duration: 60)
        var snapshot = MiuluWidgetSnapshot()
        snapshot.recent = [item("playlist", .localPlaylist(ids.playlist)), item("album", .localAlbum(ids.album)),
            item("remotePlaylist", .remotePlaylist(source: "qq", providerID: "remote")),
            item("remoteAlbum", .remoteAlbum(source: "qq", providerID: "remote")),
            item("legacyEmbedded", .tracks(one, localIDs: [ids.records[0]])),
            item("canonicalEmbedded", .tracks(one, localIDs: [UUID()], durableIDs: [ids.records[0]])),
            item("oversizedQueue", .tracks(try JSONEncoder().encode(Array(remote.prefix(25))), localIDs: Array(ids.records.prefix(25)))),
            item("dangling", .localPlaylist(ids.dangling)), item("retiredAlbum", .localAlbum(ids.retiredAlbum)),
            item("remoteSlot", .tracks(remoteData, localIDs: [UUID()], durableIDs: [nil])),
            item("unknownLegacy", .tracks(remoteData, localIDs: [UUID()])),
            item("unknownCanonical", .tracks(remoteData, localIDs: [UUID()], durableIDs: [UUID()])),
            item("localShort", .tracks(one, localIDs: [], durableIDs: [ids.records[0]])),
            item("localLong", .tracks(one, localIDs: [UUID(), UUID()], durableIDs: [ids.records[0]])),
            item("durableShort", .tracks(one, localIDs: [UUID()], durableIDs: [])),
            item("durableLong", .tracks(one, localIDs: [UUID()], durableIDs: [ids.records[0], nil])),
            item("mockSlot", .tracks(try JSONEncoder().encode([explicitMock]), localIDs: [UUID()], durableIDs: [nil]))]
        try store.write(snapshot)
        let publisher = MiuluWidgetPublisher(store: store)
        let library = LibraryCollectionStore(refreshTrackID: ids.records[0])
        let catalog = MusicCatalogService(values: remote)
        let registry = MusicSourceRegistry(service: FixturePlaylistService(values: remote))
        func queue(_ id: String, publisher selectedPublisher: MiuluWidgetPublisher? = nil,
                   context selectedContext: ModelContext? = nil) async throws -> [Track] {
            try await (selectedPublisher ?? publisher).tracksForPlayback(itemID: id, library: library,
                catalog: catalog, registry: registry, in: selectedContext ?? context)
        }
        func rejects(_ id: String, publisher selectedPublisher: MiuluWidgetPublisher? = nil,
                     context selectedContext: ModelContext? = nil) async {
            do {
                _ = try await queue(id, publisher: selectedPublisher, context: selectedContext)
                preconditionFailure("Widget item must be rejected: \(id)")
            } catch {
                check(!(error is CancellationError), "reject invalid or retired widget item: \(id)")
            }
        }
        var beats = 0
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)); beats += 1 }
        }
        let localQueue = try await queue("playlist")
        check(localQueue.count == 1000 && localQueue.map(\.name) == remote.map(\.title), "local queue preserves all 1000 members and order")
        check(library.refreshes == 0 && beats > 2, "saved account queue yields and avoids redundant network refresh")
        check(localQueue.allSatisfy { $0.modelContext == nil && $0.entityRecord == nil && $0.localRecord == nil && $0.displayValue != nil },
              "local queue holds only detached immutable display values")
        let albumQueue = try await queue("album")
        check(albumQueue.count == 1000 && albumQueue.first?.name == "Song 999" && albumQueue.last?.name == "Song 0", "canonical album preserves disc/track ordering")
        let retiredAlbum = try await queue("retiredAlbum")
        check(retiredAlbum.map(\.canonicalID) == albumQueue.map(\.canonicalID), "persisted album alias resolves the complete queue")
        let startBeats = beats
        let remoteQueue = try await queue("remotePlaylist")
        check(remoteQueue.count == 1000 && remoteQueue.map(\.providerID) == remote.map(\.catalogID), "remote playlist retains every provider endpoint in order")
        check(beats - startBeats > 2, "remote queue model assembly yields cooperatively")
        let encoded = try JSONDecoder().decode(MusicTrackSnapshot.self, from: remoteQueue[900].pendingCatalogSnapshotData!)
        check(encoded == remote[900] && remoteQueue.allSatisfy { $0.modelContext == nil && !$0.isInLibrary && $0.displayValue == nil },
              "remote DTO metadata remains intact without materializing a library record")
        let remoteAlbum = try await queue("remoteAlbum")
        check(remoteAlbum.count == 1000 && remoteAlbum.map(\.providerID) == remote.map(\.catalogID), "remote album keeps the complete transient queue")
        for id in ["legacyEmbedded", "canonicalEmbedded"] {
            let result = try await queue(id)
            check(result.count == 1 && result[0].displayValue?.localID == ids.records[0] && result[0].entityRecord == nil,
                  "resolve durable identity from \(id) without retaining its model")
        }
        let transient = try await queue("remoteSlot")
        check(transient.count == 1 && transient[0].providerID == "remote-only" && transient[0].displayValue == nil,
              "explicit nil durability slot supports a new remote recommendation")
        for id in ["oversizedQueue", "unknownLegacy", "unknownCanonical", "localShort", "localLong", "durableShort", "durableLong", "mockSlot"] {
            await rejects(id)
        }
        let recovered = try await queue("dangling")
        check(recovered.count == 1 && library.refreshes == 1, "dangling account members still trigger a real refreshed snapshot")
        try await FixtureWrites.run(in: context) { context, _ in
            let id = ids.playlist
            try context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.localID == id })).first!.lastSyncedAt = nil
        }
        _ = try await queue("playlist")
        check(library.refreshes == 2, "never-synced account playlist refreshes before using its existing queue")
        let cancelled = Task { @MainActor in _ = try await queue("remotePlaylist") }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("Cancelled selection returned a queue") }
        catch is CancellationError { check(true, "cancelled widget selection cannot commit a playable queue") }
        heartbeat.cancel(); await heartbeat.value
        let persistedTrackCount = try context.fetchCount(FetchDescriptor<Track>())
        check(persistedTrackCount == initialTrackCount,
              "queue preparation never persists disposable Track models")

        let companion = MusicTrackSnapshot(source: .netease, catalogID: "survivor", playbackID: "survivor",
            title: "Survivor", artists: ["Other"], album: "Other", pictureID: nil, lyricID: nil, duration: 240)
        let survivorID = try await FixtureWrites.run(in: context) { context, engine in
            let record = try engine.track(companion, in: context)
            record.addedAt = Date(timeIntervalSince1970: 1)
            return record.localID
        }
        var bridge = remote[0]
        bridge.alternateProviders = companion.providerReferences
        let mergeInput = bridge
        let mergedID = try await FixtureWrites.run(in: context) { context, engine in try engine.track(mergeInput, in: context).localID }
        check(mergedID == survivorID && LibraryReadStore.shared(in: context).snapshot.tracksByID[ids.records[0]] == nil,
              "real identity engine physically merges the former canonical record")
        let reopened = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: databaseURL)])
        let reader = ModelContext(reopened)
        try await LibraryReadStore.reload(in: reader)
        let restoredPublisher = MiuluWidgetPublisher(store: store)
        check(LibraryReadStore.shared(in: reader).snapshot.resolve(.track, id: ids.records[0]) == survivorID,
              "fresh SQLite container restores the durable canonical alias")
        for id in ["legacyEmbedded", "canonicalEmbedded"] {
            let result = try await queue(id, publisher: restoredPublisher, context: reader)
            check(result.count == 1 && result[0].displayValue?.localID == survivorID && result[0].source == .qq && result[0].playbackID == "0",
                  "restarted Publisher follows \(id) alias and preserves its exact QQ endpoint")
        }
        let reopenedAlbum = try await queue("retiredAlbum", publisher: restoredPublisher, context: reader)
        check(!reopenedAlbum.isEmpty, "restarted Publisher resolves a persisted album alias")
        try await FixtureWrites.run(in: reader) { context, _ in
            let record = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == survivorID })).first!
            context.delete(record)
        }
        let afterDelete = LibraryReadStore.shared(in: reader).snapshot
        check(afterDelete.resolve(.track, id: ids.records[0]) == nil, "deleted alias terminal is strictly missing")
        for id in ["legacyEmbedded", "canonicalEmbedded"] { await rejects(id, publisher: restoredPublisher, context: reader) }
        let terminalReader = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: databaseURL)])
        let terminalContext = ModelContext(terminalReader)
        try await LibraryReadStore.reload(in: terminalContext)
        let terminalPublisher = MiuluWidgetPublisher(store: store)
        await rejects("canonicalEmbedded", publisher: terminalPublisher, context: terminalContext)
        let terminalRead = LibraryReadStore.shared(in: terminalContext).snapshot
        check(terminalRead.tracks.count == 999 && terminalRead.resolve(.track, id: ids.records[0]) == nil,
              "failed Widget selections never resurrect a deleted recording, including after another restart")
        check(initialRead.displayTrack(id: ids.records[0])?.name == "Song 0", "old immutable Widget input survives physical merge and deletion")
        FileHandle.standardOutput.write(Data("Passed \(assertions) real Publisher/SQLite immutable identity, queue, restart, deletion and malformed-payload checks\n".utf8))
    }
}
