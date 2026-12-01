import AVFoundation
import Foundation
import SwiftData

// The complete production controller, gate, catalog-to-model conversion and
// queue merge run unchanged. Service effects are fakes; the history adapter
// below records calls and uses the real history engine inside the real gate.
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}
nonisolated struct MusicCatalogService: Sendable {
    let registry: MusicSourceRegistry
    let stream: @Sendable (CatalogPlaybackRequest) async throws -> URL
    init(sources: [CatalogSource] = [.qq],
         stream: @escaping @Sendable (CatalogPlaybackRequest) async throws -> URL = { _ in
             // Intent tests hold resolution until a newer selection cancels it.
             // An empty registry now correctly skips an unplayable recording.
             try await Task.sleep(for: .seconds(3600))
             throw CancellationError()
         }) {
        self.init(sources: sources, isSourceEnabled: { _ in true }, stream: stream)
    }
    init(sources: [CatalogSource], isSourceEnabled: @escaping @Sendable (CatalogSource) -> Bool,
         stream: @escaping @Sendable (CatalogPlaybackRequest) async throws -> URL) {
        registry = MusicSourceRegistry(services: Dictionary(uniqueKeysWithValues:
            sources.map { source in
                (source, source == .appleMusic
                    ? FixtureNativePlaybackSource(preview: stream) as any MusicCatalogSourceService
                    : FixturePlaybackSource(source: source) as any MusicCatalogSourceService)
            }), isSourceEnabled: isSourceEnabled)
        self.stream = stream
    }
    func search(_ query: String, sources: [CatalogSource], page: Int = 1, limit: Int) async -> [SourceSearchResult] { [] }
    func playbackCandidates(for recording: MusicTrackSnapshot, source: CatalogSource) async -> [MusicTrackSnapshot] { [] }
    func lyrics(for request: CatalogLyricsRequest) async throws -> SourceLyrics { throw CancellationError() }
    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL { try await stream(request) }
}
nonisolated struct FixturePlaybackSource: MusicCatalogSourceService, MusicOfficialPlaybackService {
    let source: CatalogSource
    func search(_ query: String, page: Int, limit: Int) async throws -> [MusicTrackSnapshot] { [] }
    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL { throw MusicServiceError.streamUnavailable }
}
nonisolated struct FixtureNativePlaybackSource: MusicCatalogSourceService, MusicNativePlaybackService {
    let source = CatalogSource.appleMusic
    let preview: @Sendable (CatalogPlaybackRequest) async throws -> URL
    func search(_ query: String, page: Int, limit: Int) async throws -> [MusicTrackSnapshot] { [] }
    func nativePlaybackID(for request: CatalogPlaybackRequest) async throws -> String { request.playbackID }
    func previewURL(for request: CatalogPlaybackRequest) async throws -> URL { try await preview(request) }
}
@MainActor enum PlayerFixturePersistence {
    static func write<Value: Sendable>(in context: ModelContext,
        isCurrent: (@MainActor () -> Bool)? = nil,
        _ operation: @escaping @Sendable (ModelContext, LocalEntityEngine) throws -> Value) async throws -> Value {
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            guard isCurrent?() ?? true else { throw CancellationError() }
            let result = try await BackgroundLibraryWriter.write(in: context.container, operation)
            try await LibraryReceiptHydrator.apply(result.receipt, in: context)
            return result.value
        }
    }
}
@MainActor final class LibraryCollectionStore {
    nonisolated enum CollectionError: Error { case missingTrack }
    struct RecordedEvent {
        let snapshot: MusicTrackSnapshot
        let reference: CatalogTrackReference?
        let playedAt: Date
    }
    var recordedEvents: [RecordedEvent] = []
    var historyHooks: LibraryWriteHooks?
    var historyAttempts: [String] = []
    func toggleFavorite(_ track: Track, in context: ModelContext) async throws {}
    func retainTrack(_ snapshot: MusicTrackSnapshot, in context: ModelContext,
                     isCurrent: @escaping @MainActor () -> Bool) async throws -> UUID? {
        try await PlayerFixturePersistence.write(in: context, isCurrent: isCurrent) { context, engine in
            try engine.track(snapshot, in: context).localID
        }
    }
    func linkProviderReferences(_ references: [CatalogTrackReference], recordingID: UUID, in context: ModelContext,
                                isCurrent: @escaping @MainActor () -> Bool) async throws {
        try await PlayerFixturePersistence.write(in: context, isCurrent: isCurrent) { context, engine in
            guard let id = try engine.resolve(.track, id: recordingID, in: context),
                  let record = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == id })).first
            else { throw CollectionError.missingTrack }
            try engine.link(references, to: record)
        }
    }
    func recordRecent(_ snapshot: MusicTrackSnapshot, recordingID: UUID?, reference: CatalogTrackReference?,
                      in context: ModelContext, playedAt: Date) async throws -> LibraryPlaylistValue {
        historyAttempts.append(snapshot.catalogID)
        let playlistID = try await CatalogSearchImporter.write(in: context, hooks: historyHooks) { context, engine in
            let record: LocalTrackRecord
            if let recordingID {
                guard let id = try engine.resolve(.track, id: recordingID, in: context),
                      let existing = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == id })).first
                else { throw CollectionError.missingTrack }
                record = existing
            } else { record = try engine.track(snapshot, in: context) }
            let playlist: Playlist
            if let existing = try context.fetch(FetchDescriptor<Playlist>()).first(where: { $0.kind == .recentlyPlayed }) {
                playlist = existing
            } else {
                playlist = Playlist(source: .mock, providerID: "fixture-recent", name: "Recent", kind: .recentlyPlayed)
                context.insert(playlist)
            }
            RecentPlaybackHistory.record(record.projection(reference: reference), in: playlist, context: context, playedAt: playedAt)
            return playlist.localID
        }
        recordedEvents.append(.init(snapshot: snapshot, reference: reference, playedAt: playedAt))
        return LibraryReadStore.shared(in: context).snapshot.playlistsByID[playlistID]!
    }
}
@MainActor final class MusicAccountStore {
    var recommendations: [MusicTrackSnapshot] = []
    var recommendationGate: QueueGate?
    func account(for source: CatalogSource) -> MusicSourceAccount? {
        MusicSourceAccount(source: source, userID: "fixture", nickname: "Fixture", avatarURL: nil)
    }
    func homeRecommendations(for source: CatalogSource) async throws -> MusicHomeRecommendations {
        let values = recommendations
        if let recommendationGate {
            return MusicHomeRecommendations(playlists: [], tracks: await recommendationGate.prepare(values))
        }
        return MusicHomeRecommendations(playlists: [], tracks: values)
    }
}

@MainActor final class HistoryHandoffProbe {
    let context: ModelContext
    private(set) var saved = 0
    init(context: ModelContext) { self.context = context }

    func afterSaved() {
        saved += 1
        guard saved == 1 else { return }
        // Simulate a bypassing editor after the worker's irreversible save.
        // The real hydrator must refuse publication and retain its recovery.
        context.insert(Playlist(source: .mock, providerID: "pending-editor", name: "Pending editor"))
    }
}
@MainActor final class SystemMediaControls {
    init(player: PlayerController) {}
    func refresh() {}
    func prepare(_ item: AVPlayerItem, for track: Track) {}
}
@MainActor final class UnlockChannelStore {
    static let shared = UnlockChannelStore()
    var enabledChannels: Set<UnblockChannel> = []
    var resolver: (@Sendable (UnblockQuery, UnblockChannel) async throws -> UnblockService.Resolved)?
    func revision(for channel: UnblockChannel) -> UInt64 { 0 }
    func recordAudioSuccess(for channel: UnblockChannel, revision: UInt64) {}
    func resolve(_ query: UnblockQuery, channel: UnblockChannel, bitrate: Int) async throws -> UnblockService.Resolved {
        guard let resolver else { throw CancellationError() }
        return try await resolver(query, channel)
    }
}
nonisolated struct CachedLyricsContent: Sendable {
    let document: LyricsDocument
    func isFresh() -> Bool { true }
}
actor LyricsContentCache {
    static let shared = LyricsContentCache()
    func cached(for request: CatalogLyricsRequest, fallback: SourceLyrics) throws -> CachedLyricsContent? { nil }
    func load(for request: CatalogLyricsRequest, fetch: @Sendable (CatalogLyricsRequest) async throws -> SourceLyrics) async throws -> CachedLyricsContent? { nil }
}

actor QueueGate {
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    private var entered = Set<String>()
    func prepare(_ values: [MusicTrackSnapshot]) async -> [MusicTrackSnapshot] {
        let key = values[0].catalogID
        entered.insert(key)
        await withCheckedContinuation { waiters[key] = $0 }
        // Deliberately ignores cancellation; real provider callbacks may also
        // finish after a newer playback selection has been made.
        return UnifiedCatalogIdentity.tracks(values)
    }
    func hasEntered(_ key: String) -> Bool { entered.contains(key) }
    func release(_ key: String) { waiters.removeValue(forKey: key)?.resume() }
}

@MainActor struct IntentFixture {
    let container: ModelContainer
    let context: ModelContext
    let player: PlayerController
    let gate = QueueGate()
    let tracks: [Track]
    init() throws {
        container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        context = ModelContext(container)
        context.autosaveEnabled = false
        tracks = ["A", "C", "D"].map { name in
            let track = Track(source: .qq, providerID: name, playbackID: name, name: name, artistNames: [name], duration: 60)
            return track
        }
        let gate = gate
        player = PlayerController(catalog: MusicCatalogService(), library: LibraryCollectionStore(),
                                  prepareCatalogQueue: { await gate.prepare($0) })
        player.play(tracks[0], in: tracks, context: context, originTitle: "original")
    }
    func pending(_ id: String) async throws -> Task<Void, Never> {
        let value = Self.snapshot(id)
        player.playCatalog(value, in: [value], context: context, originTitle: id)
        guard let task = player.catalogQueueTask else { throw ProbeFailure.failed("catalog task missing") }
        try await PlaybackIntentProbe.waitUntil("catalog \(id) reached its suspension") { await gate.hasEntered(id) }
        return task
    }
    static func snapshot(_ id: String) -> MusicTrackSnapshot {
        MusicTrackSnapshot(source: .qq, catalogID: id, playbackID: id, title: id,
                           artists: [id], album: id, pictureID: nil, lyricID: nil, duration: 60)
    }
}
nonisolated enum ProbeFailure: Error { case failed(String) }
@main @MainActor struct PlaybackIntentProbe {
    static var failures = 0
    static func log(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
    static func check(_ result: @autoclosure () -> Bool, _ name: String) {
        if result() { log("PASS \(name)") }
        else { failures += 1; log("FAIL \(name)") }
    }
    static func waitUntil(_ name: String, _ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw ProbeFailure.failed("Timed out: \(name)") }
            await Task.yield()
        }
    }
    static func menuQueueActions() async throws {
        let f = try IntentFixture()
        let original = f.player.currentTrack?.localID
        let newTrack = CatalogSearchImporter.transientTrack(from: IntentFixture.snapshot("E"))
        f.player.enqueue([f.tracks[2], newTrack, newTrack], next: true, context: f.context)
        check(f.player.queue.map(\.providerID) == ["A", "D", "E", "C"], "batch play-next preserves order and deduplicates upcoming items")
        f.player.enqueue([f.tracks[2]], next: false, context: f.context)
        check(f.player.queue.map(\.providerID) == ["A", "E", "C", "D"], "play-later moves an existing queued track to the end")
        check(f.player.currentTrack?.localID == original && f.player.queueIndex == 0, "queue menu edits preserve the active track and index")
        let duplicate = CatalogSearchImporter.transientTrack(from: IntentFixture.snapshot("E"))
        f.player.enqueue([duplicate], next: false, context: f.context)
        check(f.player.queue.filter { $0.providerID == "E" }.count == 1, "different transient objects for the same recording do not duplicate the queue")

        let a = f.tracks[0], c = f.tracks[1], d = f.tracks[2]
        f.player.play(a, in: [a, c, c, d], context: f.context)
        f.player.playFromCurrentQueue(c, at: 2, context: f.context)
        check(f.player.queueIndex == 2 && f.player.upcoming.map(\.providerID) == ["D"], "selecting a repeated queue row plays that occurrence")
        f.player.play(a, in: [a, c, c, d], context: f.context)
        f.player.removeFromQueue(c, at: 2)
        check(f.player.queue.map(\.providerID) == ["A", "C", "D"], "removing a repeated queue row preserves the other occurrence")
        f.player.play(c, in: [a, c, c, d], startingAt: 2, context: f.context)
        check(f.player.queue.map(\.providerID) == ["C", "D"], "playlist playback starts at the selected occurrence")
    }

    static func explicitActions() async throws {
        let actions: [(String, (IntentFixture) -> Void)] = [
            ("direct play", { $0.player.play($0.tracks[2], context: $0.context, originTitle: "latest") }),
            ("current queue fallback", { fixture in
                let track = Track(source: .qq, providerID: "outside", playbackID: "outside", name: "outside", duration: 60)
                fixture.player.playFromCurrentQueue(track, context: fixture.context)
            }),
            ("autoplay fallback", { $0.player.playFromAutoplayQueue($0.tracks[2], context: $0.context) }),
            ("next", { $0.player.next() }),
            ("previous", { $0.player.previous() }),
            ("restart", { $0.player.restartCurrentTrack() }),
            ("resume", { $0.player.pause(); $0.player.resume() })
        ]
        for (name, action) in actions {
            let fixture = try IntentFixture()
            let task = try await fixture.pending("pending-" + name)
            action(fixture)
            let selectedID = fixture.player.currentTrack?.localID
            let origin = fixture.player.queueOrigin
            check(task.isCancelled, "\(name) invalidates pending catalog work")
            await fixture.gate.release("pending-" + name)
            await task.value
            check(fixture.player.currentTrack?.localID == selectedID && fixture.player.queueOrigin == origin,
                  "\(name) survives a late catalog response")
        }
    }

    static func upstreamIntentAndOwnership() async throws {
        let fixture = try IntentFixture()
        let slowAlbumIntent = fixture.player.beginPlaybackIntent()
        let preloadGate = QueueGate()
        let slowAlbum = Task { @MainActor in
            let values = await preloadGate.prepare([IntentFixture.snapshot("slow-album")])
            fixture.player.playCatalog(values[0], in: values, context: fixture.context, playbackIntent: slowAlbumIntent)
        }
        try await waitUntil("upstream album preload suspended") { await preloadGate.hasEntered("slow-album") }
        fixture.player.play(fixture.tracks[1], context: fixture.context)
        await preloadGate.release("slow-album")
        await slowAlbum.value
        check(fixture.player.currentTrack?.providerID == "C" && fixture.player.catalogQueueTask == nil,
              "intent captured before preload rejects late album commit")
        fixture.player.play(fixture.tracks[2], context: fixture.context, playbackIntent: slowAlbumIntent)
        check(fixture.player.currentTrack?.providerID == "C", "stale local-playlist commit is rejected")

        let oldTask = try await fixture.pending("old-B")
        let newTask = try await fixture.pending("new-E")
        await fixture.gate.release("old-B")
        await oldTask.value
        check(!newTask.isCancelled && fixture.player.catalogQueueTask != nil,
              "old completion cannot cancel or clear the new catalog owner")
        await fixture.gate.release("new-E")
        await newTask.value
        check(fixture.player.currentTrack?.providerID == "new-E" && fixture.player.catalogQueueTask == nil,
              "new catalog queue commits without cancelling itself")

        let intended = fixture.player.beginPlaybackIntent()
        fixture.player.play(fixture.tracks[0], context: fixture.context, playbackIntent: intended)
        check(fixture.player.isCurrentPlaybackIntent(intended) && fixture.player.currentTrack?.providerID == "A",
              "accepted preparation token remains valid through commit and presentation")
        fixture.player.pause()
        fixture.player.seek(5)
        check(fixture.player.isCurrentPlaybackIntent(intended) && fixture.player.currentTrack?.providerID == "A",
              "pause and seek preserve current-track semantics")
        let other = try IntentFixture()
        other.player.play(other.tracks[2], context: other.context, playbackIntent: intended)
        check(other.player.currentTrack?.providerID == "A", "tokens from another player are rejected")
    }

    static func autoplayOwnership() async throws {
        let fixture = try IntentFixture()
        let accounts = MusicAccountStore()
        accounts.recommendationGate = fixture.gate
        accounts.recommendations = [IntentFixture.snapshot("rec-old")]
        fixture.player.setAutoplayEnabled(true, context: fixture.context, accounts: accounts)
        let old = fixture.player.autoplayTask!
        try await waitUntil("old recommendation entered") { await fixture.gate.hasEntered("rec-old") }
        accounts.recommendations = [IntentFixture.snapshot("rec-new")]
        fixture.player.retryAutoplay(context: fixture.context, accounts: accounts)
        let latest = fixture.player.autoplayTask!
        try await waitUntil("new recommendation entered") { await fixture.gate.hasEntered("rec-new") }
        await fixture.gate.release("rec-old")
        await old.value
        check(fixture.player.isLoadingAutoplay && fixture.player.autoplayTask != nil,
              "cancelled old autoplay owner cannot clear the replacement loading state")
        await fixture.gate.release("rec-new")
        await latest.value
        check(!fixture.player.isLoadingAutoplay && fixture.player.autoplayQueue.first?.providerID == "rec-new",
              "replacement autoplay request publishes current content and ends loading")

        accounts.recommendations = [IntentFixture.snapshot("rec-disabled")]
        fixture.player.retryAutoplay(context: fixture.context, accounts: accounts)
        let disabled = fixture.player.autoplayTask!
        try await waitUntil("disabled recommendation entered") { await fixture.gate.hasEntered("rec-disabled") }
        fixture.player.setAutoplayEnabled(false, context: fixture.context, accounts: accounts)
        await fixture.gate.release("rec-disabled")
        await disabled.value
        check(!fixture.player.isLoadingAutoplay && fixture.player.autoplayTask == nil && fixture.player.autoplayQueue.isEmpty,
              "disabling autoplay cannot be undone by a late provider response")
    }

    static func preparationCallbacks() async throws {
        let fixture = try IntentFixture()
        var selectedIDs: [String] = []
        let value = IntentFixture.snapshot("prepared-B")
        fixture.player.playCatalog(value, in: [value], context: fixture.context, onPrepared: {
            selectedIDs.append(fixture.player.currentTrack?.providerID ?? "missing")
        })
        let task = fixture.player.catalogQueueTask!
        try await waitUntil("preparation callback gate entered") { await fixture.gate.hasEntered("prepared-B") }
        check(fixture.player.currentTrack?.providerID == "A" && selectedIDs.isEmpty,
              "existing A does not signal that pending B has been selected")
        await fixture.gate.release("prepared-B")
        await task.value
        check(selectedIDs == ["prepared-B"], "queue commit delivers one callback for selected B")

        let cancelled = IntentFixture.snapshot("cancelled-B")
        fixture.player.playCatalog(cancelled, context: fixture.context, onPrepared: { selectedIDs.append("cancelled") })
        let stale = fixture.player.catalogQueueTask!
        try await waitUntil("cancelled callback gate entered") { await fixture.gate.hasEntered("cancelled-B") }
        fixture.player.play(fixture.tracks[1], context: fixture.context)
        await fixture.gate.release("cancelled-B")
        await stale.value
        check(selectedIDs == ["prepared-B"], "superseded catalog preparation never calls the old presenter")

        let directlyCancelled = IntentFixture.snapshot("directly-cancelled")
        fixture.player.playCatalog(directlyCancelled, context: fixture.context, onPrepared: { selectedIDs.append("directly-cancelled") })
        let directTask = fixture.player.catalogQueueTask!
        try await waitUntil("directly cancelled callback entered") { await fixture.gate.hasEntered("directly-cancelled") }
        directTask.cancel()
        await fixture.gate.release("directly-cancelled")
        await directTask.value
        check(selectedIDs == ["prepared-B"], "cancelled preparation does not call a presenter even with the same intent")

        var unavailable = IntentFixture.snapshot("no-playable-provider")
        unavailable.hasPrimaryProvider = false
        fixture.player.playCatalog(unavailable, context: fixture.context, onPrepared: { selectedIDs.append("unavailable") })
        let unavailableTask = fixture.player.catalogQueueTask!
        try await waitUntil("unavailable selection preparation entered") { await fixture.gate.hasEntered("no-playable-provider") }
        await fixture.gate.release("no-playable-provider")
        await unavailableTask.value
        check(selectedIDs == ["prepared-B"] && fixture.player.currentTrack?.providerID == "C",
              "a preparation with no selected provider does not report a committed queue")
    }

    static func queuedPersistence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-player-writes-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema(MiuluSchema.models)
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, url: directory.appendingPathComponent("fixture.store"))
        ])
        let context = ModelContext(container)
        LibraryPersistence.configure(context)
        let library = LibraryCollectionStore()
        let player = PlayerController(catalog: MusicCatalogService(sources: []), library: library)
        let gate = QueueGate()
        let holder = Task { @MainActor in
            try await LibraryPersistence.withExclusiveAccess(in: context) {
                _ = await gate.prepare([IntentFixture.snapshot("database-held")])
            }
        }
        try await waitUntil("exclusive database lease held") { await gate.hasEntered("database-held") }
        let a = CatalogSearchImporter.transientTrack(from: IntentFixture.snapshot("heard-A"))
        let b = CatalogSearchImporter.transientTrack(from: IntentFixture.snapshot("heard-B"))
        player.play(a, context: context)
        check(player.currentTrack === a && player.isResolving, "selecting A responds while database lease is held")
        player.confirmPlaybackForTesting()
        player.confirmPlaybackForTesting()
        let discovered = CatalogTrackReference(id: .init(source: .joox, kind: .track, providerID: "late-A"),
            playbackID: "late-A", providerType: nil, lyricID: nil, duration: 60)
        let staleReferences = player.retainDiscoveredReferencesForTesting([discovered])
        await Task.yield()
        check(LibraryReadStore.shared(in: context).snapshot.tracks.isEmpty && library.recordedEvents.isEmpty,
              "held lease prevents materialization and history writes")
        player.play(b, context: context)
        check(player.currentTrack === b, "new B intent does not wait for A persistence")
        player.confirmPlaybackForTesting()
        player.confirmPlaybackForTesting()
        await gate.release("database-held")
        try await holder.value
        await player.waitForPersistenceForTesting()
        await staleReferences?.value
        await player.waitForResolutionForTesting()
        check(player.currentTrack === b && a.displayValue == nil && b.displayValue != nil,
              "late A materialization never rebinds the current B selection")
        check(b.entityRecord == nil && b.localRecord == nil && b.album?.entityRecord == nil && b.album?.localRecord == nil
              && b.artists.allSatisfy { $0.entityRecord == nil && $0.localRecord == nil },
              "playing display graph holds no canonical model references")
        check(library.recordedEvents.map { $0.snapshot.catalogID } == ["heard-A", "heard-B"],
              "heard A survives a skip and each occurrence is archived once in FIFO order")
        check(library.recordedEvents.map { $0.reference?.playbackID } == ["heard-A", "heard-B"],
              "history retains each audible occurrence's original provider endpoint")
        let read = LibraryReadStore.shared(in: context).snapshot
        check(read.tracks.count == 2 && read.tracks.allSatisfy { $0.playCount == 1 },
              "two confirmed occurrences persist as two lifetime listens in real SQLite")
        check(!read.tracks.flatMap(\.providerReferences).contains { $0.searchID == discovered.searchID },
              "late discovered references from A cannot be linked after B is selected")
        let recent = read.playlists.first { $0.kind == .recentlyPlayed }
        check(recent?.entryIDs.count == 2 && recent?.orderedEntries(in: read).allSatisfy { $0.recentPlayCount == 1 } == true,
              "duplicate playback confirmations do not duplicate recent entries/counts")
        let currentReferences = player.retainDiscoveredReferencesForTesting([discovered])
        await currentReferences?.value
        await player.waitForPersistenceForTesting()
        check(b.displayValue?.providerReferences.contains { $0.searchID == discovered.searchID } == true,
              "current generation can persist a discovered provider under the lease")

        let originalID = b.localID
        let originalEndpoint = b.providerReference
        let canonicalID = b.displayValue!.localID
        let generation = player.resolutionGenerationForTesting
        let historyCount = library.recordedEvents.count
        let sessionHistoryCount = player.sessionPlaybackHistory.count
        let playingItem = AVPlayerItem(asset: AVMutableComposition())
        player.routePlayer.replaceCurrentItem(with: playingItem)
        try await PlayerFixturePersistence.write(in: context) { context, _ in
            let record = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == canonicalID })).first!
            record.title = "Fresh B metadata"
            record.albumName = "Fresh album"
        }
        await player.waitForPersistenceForTesting()
        check(player.currentTrack === b && player.queue.first === b && b.name == "Fresh B metadata"
              && b.albumName == "Fresh album", "external commit refreshes copied current and queue metadata in place")
        check(b.localID == originalID && b.displayValue?.localID == canonicalID && b.providerReference == originalEndpoint,
              "external metadata refresh preserves projected UUID, canonical UUID and provider endpoint")
        check(player.routePlayer.currentItem === playingItem && player.resolutionGenerationForTesting == generation,
              "external metadata refresh does not restart audio or source resolution")
        check(library.recordedEvents.count == historyCount && player.sessionPlaybackHistory.count == sessionHistoryCount,
              "external metadata refresh creates neither recent nor session history")

        let companion = MusicTrackSnapshot(source: .netease, catalogID: "merge-companion", playbackID: "merge-companion",
            title: "Companion", artists: ["Companion"], album: "Companion", pictureID: nil, lyricID: nil, duration: 60)
        let companionID = try await PlayerFixturePersistence.write(in: context) { context, engine in
            let record = try engine.track(companion, in: context)
            record.addedAt = Date(timeIntervalSince1970: 1)
            return record.localID
        }
        var bridge = IntentFixture.snapshot("heard-B")
        bridge.alternateProviders = companion.providerReferences
        let mergeInput = bridge
        let oldRead = LibraryReadStore.shared(in: context).snapshot
        let survivorID = try await PlayerFixturePersistence.write(in: context) { context, engine in
            let survivor = try engine.track(mergeInput, in: context)
            survivor.title = "Merged B metadata"
            return survivor.localID
        }
        await player.waitForPersistenceForTesting()
        let merged = LibraryReadStore.shared(in: context).snapshot
        check(survivorID == companionID && survivorID != canonicalID && merged.tracksByID[canonicalID] == nil
              && merged.resolve(.track, id: canonicalID) == survivorID,
              "real background engine physically merges B and publishes a durable typed alias")
        check(player.currentTrack === b && b.localID == originalID && b.displayValue?.localID == survivorID
              && b.providerReference == originalEndpoint && b.name == "Merged B metadata",
              "merge refresh follows canonical alias while preserving the active occurrence and endpoint")
        check(player.routePlayer.currentItem === playingItem && player.resolutionGenerationForTesting == generation
              && library.recordedEvents.count == historyCount,
              "merge publication does not restart audio or archive another listen")
        check(oldRead.displayTrack(id: canonicalID)?.name == "Fresh B metadata",
              "an old immutable display graph remains readable after physical canonical deletion")
        try await PlayerFixturePersistence.write(in: context) { context, _ in
            let record = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == survivorID })).first!
            context.delete(record)
        }
        await player.waitForPersistenceForTesting()
        check(LibraryReadStore.shared(in: context).snapshot.resolve(.track, id: canonicalID) == nil,
              "a durable alias whose target was deleted resolves strictly to missing")
        check(player.currentTrack === b && b.name == "Merged B metadata" && b.displayValue?.localID == survivorID
              && player.routePlayer.currentItem === playingItem && player.resolutionGenerationForTesting == generation,
              "deleting the current canonical record leaves safe value metadata and existing audio intact")
        check(merged.displayTrack(id: canonicalID)?.name == "Merged B metadata",
              "the preceding snapshot stays readable after its survivor is deleted")
        // A fresh explicit selection creates a new audible generation; a
        // restart/seek of the existing AVPlayerItem intentionally does not.
        player.play(b, context: context)
        player.confirmPlaybackForTesting()
        await player.waitForPersistenceForTesting()
        let c = CatalogSearchImporter.transientTrack(from: IntentFixture.snapshot("heard-C"))
        player.play(c, context: context)
        player.confirmPlaybackForTesting()
        await player.waitForPersistenceForTesting()
        check(library.recordedEvents.map { $0.snapshot.catalogID } == ["heard-A", "heard-B", "heard-C"]
              && LibraryReadStore.shared(in: context).snapshot.resolve(.track, id: canonicalID) == nil,
              "deleted canonical history is terminal, never resurrects it and does not block the following listen")

        let otherContainer = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let otherContext = ModelContext(otherContainer)
        player.attach(to: otherContext)
        let cID = c.displayValue!.localID
        let cTitle = c.name
        try await PlayerFixturePersistence.write(in: context) { context, _ in
            let record = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == cID })).first!
            record.title = "Old context response"
        }
        await player.waitForPersistenceForTesting()
        check(c.name == cTitle, "a prior context's external commit cannot update the newly attached player context")
        let reopened = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, url: directory.appendingPathComponent("fixture.store"))
        ])
        let reader = ModelContext(reopened)
        try await LibraryReadStore.reload(in: reader)
        let durable = LibraryReadStore.shared(in: reader).snapshot
        check(durable.tracks.count == 2 && durable.tracks.allSatisfy { $0.playCount == 1 }
              && durable.resolve(.track, id: canonicalID) == nil,
              "a reopened SQLite container preserves listens and rejects the deleted alias target")
    }

    static func committedHistoryHandoff() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-history-handoff-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema(MiuluSchema.models)
        let url = directory.appendingPathComponent("fixture.store")
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
        let context = ModelContext(container)
        LibraryPersistence.configure(context)
        let initialTracks = ["handoff-A", "handoff-B"].map(IntentFixture.snapshot)
        let ids = try await PlayerFixturePersistence.write(in: context) { context, engine in
            try initialTracks.map { value in
                try engine.track(value, in: context).localID
            }
        }
        let initial = LibraryReadStore.shared(in: context).snapshot
        let a = initial.displayTrack(id: ids[0])!
        let b = initial.displayTrack(id: ids[1])!
        let library = LibraryCollectionStore()
        let probe = HistoryHandoffProbe(context: context)
        library.historyHooks = LibraryWriteHooks(afterSaved: { await probe.afterSaved() })
        let player = PlayerController(catalog: MusicCatalogService(sources: []), library: library)
        let gate = QueueGate()
        let holder = Task { @MainActor in
            try await LibraryPersistence.withExclusiveAccess(in: context) {
                _ = await gate.prepare([IntentFixture.snapshot("hold-history")])
            }
        }
        try await waitUntil("history lease held") { await gate.hasEntered("hold-history") }
        player.play(a, context: context)
        player.confirmPlaybackForTesting()
        player.play(b, context: context)
        player.confirmPlaybackForTesting()
        await gate.release("hold-history")
        try await holder.value
        await player.waitForPersistenceForTesting()
        check(probe.saved == 1 && context.hasChanges,
              "afterSaved publication failure commits A while the queued B cannot pass pending recovery")
        check(LibraryReadStore.shared(in: context).snapshot.revision == initial.revision,
              "handoff failure keeps the previous immutable read snapshot")
        let beforeRepair = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
        let diskBefore = ModelContext(beforeRepair)
        try await LibraryReadStore.reload(in: diskBefore)
        let persisted = LibraryReadStore.shared(in: diskBefore).snapshot
        check(persisted.tracksByID[ids[0]]?.playCount == 1 && persisted.tracksByID[ids[1]]?.playCount == 0,
              "independent SQLite reader proves A saved exactly once and B has not written")

        // The editor explicitly abandons only its injected unsaved change.
        // A normal playback signal then retries the blocked FIFO after backoff.
        context.rollback()
        try await Task.sleep(for: .milliseconds(2_100))
        player.confirmPlaybackForTesting()
        await player.waitForPersistenceForTesting()
        let recovered = LibraryReadStore.shared(in: context).snapshot
        check(probe.saved == 2 && library.historyAttempts.filter { $0 == "handoff-A" }.count == 1,
              "committed handoff failure consumes A without replaying its recordRecent command")
        check(recovered.tracksByID[ids[0]]?.playCount == 1 && recovered.tracksByID[ids[1]]?.playCount == 1,
              "successful gate recovery precedes B and both audible occurrences remain exactly once")
        let recent = recovered.playlists.first { $0.kind == .recentlyPlayed }!
        check(recent.orderedEntries(in: recovered).count == 2
              && recent.orderedEntries(in: recovered).allSatisfy { $0.recentPlayCount == 1 },
              "handoff recovery does not duplicate recent membership counters")
    }

    static func main() async throws {
#if MIULU_CARPLAY_PRESENTATION_BASELINE
        let carplay = try IntentFixture()
        let pending = try await carplay.pending("pending-B")
        let presentation = CarPlayPresentationBaseline(player: carplay.player)
        presentation.awaitingCatalogPlayback = true
        presentation.refreshPlayback()
        check(presentation.presentations == 0, "CarPlay must wait for B instead of presenting existing A")
        await carplay.gate.release("pending-B")
        await pending.value
        if failures > 0 { log("FAILED original CarPlay presentation policy"); exit(1) }
        return
#else
        let current = try IntentFixture()
        let pending = try await current.pending("B")
        current.player.playFromCurrentQueue(current.tracks[1], context: current.context)
        check(current.player.currentTrack?.providerID == "C", "new current-queue selection starts")
        await current.gate.release("B")
        await pending.value
        check(current.player.currentTrack?.providerID == "C", "late catalog B cannot replace selected current-queue C")

        let autoplay = try IntentFixture()
        let accounts = MusicAccountStore()
        accounts.recommendations = [IntentFixture.snapshot("auto-D")]
        autoplay.player.setAutoplayEnabled(true, context: autoplay.context, accounts: accounts)
        try await waitUntil("autoplay queue loaded") { !autoplay.player.isLoadingAutoplay }
        guard let selected = autoplay.player.autoplayQueue.first else { throw ProbeFailure.failed("autoplay fixture empty") }
        let pendingAutoplay = try await autoplay.pending("B-auto")
        autoplay.player.playFromAutoplayQueue(selected, context: autoplay.context)
        check(autoplay.player.currentTrack?.providerID == "auto-D", "autoplay selection starts")
        await autoplay.gate.release("B-auto")
        await pendingAutoplay.value
        check(autoplay.player.currentTrack?.providerID == "auto-D", "late catalog B cannot replace selected autoplay D")
        let staleAutoplay = try IntentFixture()
        let gatedAccounts = MusicAccountStore()
        gatedAccounts.recommendations = [IntentFixture.snapshot("seed-A-recommendation")]
        gatedAccounts.recommendationGate = staleAutoplay.gate
        staleAutoplay.player.setAutoplayEnabled(true, context: staleAutoplay.context, accounts: gatedAccounts)
        guard let recommendationTask = staleAutoplay.player.autoplayTask else { throw ProbeFailure.failed("recommendation task missing") }
        try await waitUntil("recommendation request entered") { await staleAutoplay.gate.hasEntered("seed-A-recommendation") }
        staleAutoplay.player.playFromCurrentQueue(staleAutoplay.tracks[1], context: staleAutoplay.context)
        gatedAccounts.recommendationGate = nil
        gatedAccounts.recommendations = [IntentFixture.snapshot("seed-C-recommendation")]
        await staleAutoplay.gate.release("seed-A-recommendation")
        await recommendationTask.value
        // The old task has definitively returned; no time-based completion guess.
        if let replacement = staleAutoplay.player.autoplayTask { await replacement.value }
        check(!staleAutoplay.player.isLoadingAutoplay, "seed change cannot leave autoplay loading after owner exits")
        check(staleAutoplay.player.autoplayQueue.first?.providerID == "seed-C-recommendation",
              "new seed receives current recommendations")
        try await menuQueueActions()
        try await explicitActions()
        try await upstreamIntentAndOwnership()
        try await autoplayOwnership()
        try await preparationCallbacks()
        try await queuedPersistence()
        try await committedHistoryHandoff()
        try await terminalPlaybackFailures()
        try await playbackModesAndTransitions()
        try await nativePlaybackDispatch()
        try await playbackAuditions()
        if failures > 0 { log("FAILED \(failures) playback-intent regressions"); exit(1) }
        log("PASS playback-intent scenarios")
#endif
    }
}
