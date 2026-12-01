import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}
// Artwork search is outside these scenarios. Real account registry, collection
// store, importer, and SwiftData models run against in-memory and SQLite fixtures.
nonisolated struct MusicCatalogService {
    let registry: MusicSourceRegistry
    func search(_ query: String, sources: [CatalogSource], limit: Int) async -> [SourceSearchResult] { [] }
}
nonisolated enum PlaylistProbeError: Error { case unavailable }
nonisolated struct PlaylistMutationCall: Sendable {
    let method: String
    let id: String
    let type: Int?
    let playlist: String
    let session: Int
}
actor PlaylistProbeGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var entries = 0
    func wait() async {
        entries += 1
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() {
        isOpen = true
        let continuations = waiting
        waiting = []
        continuations.forEach { $0.resume() }
    }
}
nonisolated struct PlaylistProbeResponse<Value: Sendable>: Sendable {
    let value: Value
    var gate: PlaylistProbeGate? = nil
    var fails = false
}
actor PlaylistFixtureService: MusicCatalogSourceService, MusicAccountPlaylistMutationService {
    nonisolated let source: CatalogSource
    private var listResponses: [String: [PlaylistProbeResponse<[MusicPlaylistSnapshot]>]] = [:]
    private var trackResponses: [String: [PlaylistProbeResponse<[MusicTrackSnapshot]>]] = [:]
    private var listsStarted: [String: Int] = [:]
    private var listsCompleted: [String: Int] = [:]
    private var tracksStarted: [String: Int] = [:]
    private var mutationResponses: [String: [PlaylistProbeResponse<Bool>]] = [:]
    private var mutations: [PlaylistMutationCall] = []
    private var mutationSession = 0
    private var switchSessionAfterAdd = false
    private var mutationOwner = "one"
    init(_ source: CatalogSource) { self.source = source }
    func enqueueLists(_ response: PlaylistProbeResponse<[MusicPlaylistSnapshot]>, userID: String) {
        listResponses[userID, default: []].append(response)
    }
    func enqueueTracks(_ response: PlaylistProbeResponse<[MusicTrackSnapshot]>, playlistID: String) {
        trackResponses[playlistID, default: []].append(response)
    }
    func listCalls(_ userID: String) -> Int { listsStarted[userID, default: 0] }
    func completedListCalls(_ userID: String) -> Int { listsCompleted[userID, default: 0] }
    func trackCalls(_ playlistID: String) -> Int { tracksStarted[playlistID, default: 0] }
    func search(_ query: String, page: Int, limit: Int) -> [MusicTrackSnapshot] { [] }
    func playlists(for account: MusicSourceAccount) async throws -> [MusicPlaylistSnapshot] {
        listsStarted[account.userID, default: 0] += 1
        guard var queued = listResponses[account.userID], !queued.isEmpty else {
            preconditionFailure("Unexpected playlist-list request for \(account.id)")
        }
        let response = queued.removeFirst()
        listResponses[account.userID] = queued
        // Intentionally ignore task cancellation, as an already-completed
        // network callback may still arrive after a user switches accounts.
        await response.gate?.wait()
        if response.fails { throw PlaylistProbeError.unavailable }
        listsCompleted[account.userID, default: 0] += 1
        return response.value
    }
    func playlistTracks(id: String) async throws -> [MusicTrackSnapshot] {
        tracksStarted[id, default: 0] += 1
        guard var queued = trackResponses[id], !queued.isEmpty else {
            throw PlaylistProbeError.unavailable
        }
        let response = queued.removeFirst()
        trackResponses[id] = queued
        await response.gate?.wait()
        if response.fails { throw PlaylistProbeError.unavailable }
        return response.value
    }
    func enqueueMutation(_ method: String, response: PlaylistProbeResponse<Bool>) {
        mutationResponses[method, default: []].append(response)
    }
    func mutationCalls() -> [PlaylistMutationCall] { mutations }
    func switchAfterNextAdd() { switchSessionAfterAdd = true }
    func playlistMutationContext(ownerAccountID: String) throws -> MusicPlaylistMutationContext {
        let value = MusicPlaylistMutationContext(source: source, ownerAccountID: ownerAccountID, sessionID: String(mutationSession))
        try validatePlaylistMutationContext(value)
        return value
    }
    func validatePlaylistMutationContext(_ context: MusicPlaylistMutationContext) throws {
        try Task.checkCancellation()
        guard context.source == source, context.ownerAccountID == "\(source.rawValue):\(mutationOwner)",
              context.sessionID == String(mutationSession) else { throw CancellationError() }
    }
    func addTrack(id: String, providerType: Int?, to playlistID: String, context: MusicPlaylistMutationContext) async throws {
        try validatePlaylistMutationContext(context)
        try await mutate("add", id: id, type: providerType, playlist: playlistID)
    }
    func removeTrack(id: String, providerType: Int?, from playlistID: String, context: MusicPlaylistMutationContext) async throws {
        try validatePlaylistMutationContext(context)
        try await mutate("remove", id: id, type: providerType, playlist: playlistID)
    }
    func addTrack(id: String, to playlistID: String) async throws {
        try await addTrack(id: id, providerType: nil, to: playlistID)
    }
    func removeTrack(id: String, from playlistID: String) async throws {
        try await removeTrack(id: id, providerType: nil, from: playlistID)
    }
    func addTrack(id: String, providerType: Int?, to playlistID: String) async throws {
        try await mutate("add", id: id, type: providerType, playlist: playlistID)
    }
    func removeTrack(id: String, providerType: Int?, from playlistID: String) async throws {
        try await mutate("remove", id: id, type: providerType, playlist: playlistID)
    }
    private func mutate(_ method: String, id: String, type: Int?, playlist: String) async throws {
        try Task.checkCancellation()
        let response: PlaylistProbeResponse<Bool>
        if var queued = mutationResponses[method], !queued.isEmpty {
            response = queued.removeFirst()
            mutationResponses[method] = queued
        } else { response = .init(value: true) }
        mutations.append(.init(method: method, id: id, type: type, playlist: playlist, session: mutationSession))
        await response.gate?.wait()
        if response.fails { throw PlaylistProbeError.unavailable }
        // Simulates a completed remote write followed by a session transition
        // before the caller resumes on MainActor, not an unguarded HTTP reply.
        if method == "add", switchSessionAfterAdd {
            switchSessionAfterAdd = false
            mutationSession += 1
        }
    }
}

@MainActor final class PlaylistFixtureSessions {
    let authority = LibraryCommitAuthority()
    var values: [CatalogSource: LibraryCollectionStore.AccountSession] = [:] {
        didSet {
            for source in Set(oldValue.keys).union(values.keys) where oldValue[source] != values[source] {
                authority.revoke(for: source.rawValue); authority.revoke(for: "roster")
            }
        }
    }
    private(set) var reads: [CatalogSource: Int] = [:]
    func snapshot(for source: CatalogSource) -> LibraryCollectionStore.AccountSession? {
        reads[source, default: 0] += 1
        return values[source]
    }
}

// Tests bind to the same published DTO graph as views. This handle keeps only
// values/ReadStore, never a Playlist/Entry model, and forwards real service calls.
@MainActor final class FixturePlaylist {
    let initial: LibraryPlaylistValue
    let read: LibraryReadStore
    init(_ initial: LibraryPlaylistValue, read: LibraryReadStore) { self.initial=initial;self.read=read }
    var value: LibraryPlaylistValue { read.snapshot.playlistsByID[initial.localID] ?? initial }
    var localID: UUID { initial.localID }
    var name: String { value.name }
    var remoteTrackCount: Int { value.remoteTrackCount }
    var lastSyncedAt: Date? { value.lastSyncedAt }
    var entries: [FixtureEntry] {
        (read.snapshot.playlistsByID[localID]?.orderedEntries(in:read.snapshot) ?? []).map { FixtureEntry(value:$0,snapshot:read.snapshot) }
    }
    var orderedEntries: [FixtureEntry] { entries }
}
@MainActor struct FixtureEntry {
    let value: LibraryEntryValue
    let snapshot: LibraryReadSnapshot
    var localID: UUID { value.localID }
    var record: LibraryTrackValue? { value.recordingID.flatMap { snapshot.tracksByID[$0] } }
    var resolvedSourceIdentity: String? { value.providerReference.map { "\($0.id.source.rawValue):\($0.playbackID)" } }
}
nonisolated final class PlaylistSaveFailure: @unchecked Sendable {
    private let lock=NSLock()
    private var value=false
    var enabled: Bool {
        get {lock.lock();defer {lock.unlock()};return value}
        set {lock.lock();value=newValue;lock.unlock()}
    }
}
@MainActor struct PlaylistFixture {
    let container: ModelContainer
    let context: ModelContext
    let library: LibraryCollectionStore
    let sessions=PlaylistFixtureSessions()

    init(_ services:[CatalogSource:PlaylistFixtureService],diskURL:URL?=nil,writeHooks:LibraryWriteHooks?=nil)throws {
        let configuration=diskURL.map {ModelConfiguration(url:$0,cloudKitDatabase:.none)} ?? ModelConfiguration(isStoredInMemoryOnly:true)
        container=try ModelContainer(for:Schema(MiuluSchema.models),configurations:[configuration])
        context=ModelContext(container);context.autosaveEnabled=false
        let sessions=sessions,authority=sessions.authority
        library=LibraryCollectionStore(registry:MusicSourceRegistry(services:services.mapValues {$0 as any MusicCatalogSourceService}),
            accountSession:{sessions.snapshot(for:$0)},commitTicket:{ source,_ in authority.ticket(for:source.rawValue) },
            rosterCommitTicket:{authority.ticket(for:"roster")},writeHooks:writeHooks)
    }
    func addPlaylist(_ id:String,account:MusicSourceAccount)async throws->FixturePlaylist {
        let playlist=Playlist(source:account.source,providerID:id,name:id,ownership:.account,ownerAccountID:account.id,isEditable:true)
        context.insert(playlist);sessions.values[account.source] = .init(accountID:account.id,version:0)
        try context.save();try await LibraryReadStore.reload(in:context)
        return FixturePlaylist(LibraryReadStore.shared(in:context).snapshot.playlistsByID[playlist.localID]!,read:LibraryReadStore.shared(in:context))
    }
    func savedPlaylists()throws->[Playlist] {try ModelContext(container).fetch(FetchDescriptor<Playlist>())}
}
@MainActor extension LibraryCollectionStore {
    func refreshAccountPlaylist(_ playlist:FixturePlaylist,context:ModelContext,forceRefresh:Bool)async throws {
        try await refreshAccountPlaylist(playlist.value,context:context,forceRefresh:forceRefresh)
    }
    func add(_ track:Track,to playlist:FixturePlaylist,in context:ModelContext)async throws {
        try await add(track,to:playlist.value,in:context)
    }
    func remove(_ entry:FixtureEntry,from playlist:FixturePlaylist,in context:ModelContext)async throws {
        try await remove(entry.value,from:playlist.value,in:context)
    }
    func move(_ entry:FixtureEntry,from source:FixturePlaylist,to target:FixturePlaylist,in context:ModelContext)async throws {
        try await move(entry.value,from:source.value,to:target.value,in:context)
    }
}
@MainActor extension AccountPlaylistImporter {
    static func apply(_ snapshots:[MusicTrackSnapshot],to playlist:FixturePlaylist,in context:ModelContext,
                      progress:(@MainActor (PlaylistSyncProgress) -> Void)?=nil,hooks:LibraryWriteHooks?=nil)async throws {
        try await apply(snapshots,to:playlist.value,in:context,progress:progress,hooks:hooks)
    }
}

// A synchronous hook gate blocks only the private writer executor. The main
// actor observes/revokes the transaction without sharing any SwiftData object.
nonisolated final class PlaylistWorkerGate: @unchecked Sendable {
    private let condition=NSCondition()
    private var target: LibraryWriteHooks.Event?
    private var hit=false
    private var open=false
    func arm(_ event: LibraryWriteHooks.Event) {
        condition.lock();target=event;hit=false;open=false;condition.unlock()
    }
    var reached: Bool {condition.lock();defer {condition.unlock()};return hit}
    func event(_ event: LibraryWriteHooks.Event, _ main: Bool) {
        condition.lock();defer {condition.unlock()}
        guard target == event else {return}
        precondition(!main,"Database worker hook must be off MainActor")
        target=nil;hit=true
        while !open {condition.wait()}
    }
    func release() {condition.lock();open=true;condition.broadcast();condition.unlock()}
}

@MainActor final class PlaylistHandoffInjection {
    weak var context:ModelContext?
    var enabled=false
    var insertedID:UUID?
    func inject() {
        guard enabled,let context else {return}
        enabled=false
        let value=Playlist(source:.mock,providerID:"publication-pending",name:"Pending compatibility edit")
        context.insert(value);insertedID=value.localID
    }
}

@main struct AccountPlaylistLifecycleProbe {
    nonisolated static func print(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }
    @MainActor static func expect(_ condition: Bool, _ message: String) {
        precondition(condition, message)
        print("ok: \(message)")
    }
    static func account(_ user: String, source: CatalogSource = .qq) -> MusicSourceAccount {
        MusicSourceAccount(source: source, userID: user, nickname: user, avatarURL: nil)
    }
    static func list(_ id: String, account: MusicSourceAccount) -> MusicPlaylistSnapshot {
        MusicPlaylistSnapshot(source: account.source, externalID: id, title: id, subtitle: "",
                              artworkURL: nil, trackCount: 2, ownerAccountID: account.userID, isEditable: true)
    }
    static func track(_ id: Int, source: CatalogSource = .qq) -> MusicTrackSnapshot {
        MusicTrackSnapshot(source: source, catalogID: "track-\(id)", playbackID: "track-\(id)",
                           title: "Song \(id)", artists: ["Fixture Artist"], album: "Fixture Album",
                           pictureID: nil, lyricID: nil, duration: 200)
    }
    static func entered(_ gate: PlaylistProbeGate) async throws {
        for _ in 0..<400 {
            if await gate.entries > 0 { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Expected provider request to start independently within two seconds")
    }
    @MainActor static func cancelled(_ task: Task<Void, Error>, _ message: String) async throws {
        do {
            try await task.value
            preconditionFailure("Expected CancellationError: \(message)")
        } catch is CancellationError { print("ok: \(message)") }
    }

    @MainActor static func workerWrite<T: Sendable>(_ context: ModelContext,
        _ body: @escaping @Sendable (ModelContext, LocalEntityEngine) throws -> T) async throws -> T {
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            let result=try await BackgroundLibraryWriter.write(in:context.container,body)
            try await LibraryReceiptHydrator.apply(result.receipt,in:context)
            return result.value
        }
    }
    @MainActor static func workerEntered(_ gate: PlaylistWorkerGate) async throws {
        let deadline=ContinuousClock.now + .seconds(60)
        while !gate.reached {
            if ContinuousClock.now >= deadline {
                print("FAIL: real private writer phase not reached within 60 seconds")
                preconditionFailure("Private writer hook timeout")
            }
            try await Task.sleep(for:.milliseconds(2))
        }
    }

    @MainActor static func sharedPlaylistRefresh() async throws {
        let service = PlaylistFixtureService(.qq)
        let fixture = try PlaylistFixture([.qq: service])
        let playlist = try await fixture.addPlaylist("shared", account: account("one"))
        let gate = PlaylistProbeGate()
        await service.enqueueTracks(.init(value: (0..<32).map { track($0) }, gate: gate), playlistID: "shared")
        let first = Task { try await fixture.library.refreshAccountPlaylist(playlist, context: fixture.context, forceRefresh: false) }
        try await entered(gate)
        let activity = fixture.library.playlistSyncProgress.activities[playlist.localID]!
        expect(activity.isRunning && activity.isInitialSync && activity.progress.phase == .fetching
               && activity.progress.total == nil && activity.estimatedTotal == nil,
               "gated network activity reports fetching with an unknown count")
        var secondReturned = false
        let second = Task {
            try await fixture.library.refreshAccountPlaylist(playlist, context: fixture.context, forceRefresh: true)
            secondReturned = true
        }
        try await Task.sleep(for: .milliseconds(20))
        expect(fixture.library.playlistSyncProgress.activities[playlist.localID] === activity,
               "joined callers reuse the same observable activity")
        expect(!secondReturned && playlist.entries.isEmpty, "a second refresh waits until the shared import has committed")
        first.cancel()
        await gate.release()
        try await second.value
        try await cancelled(first, "one cancelled refresh waiter does not cancel the shared import")
        expect(playlist.entries.count == 32 && playlist.remoteTrackCount == 32,
               "all waiting callers observe the complete saved membership")
        expect(await service.trackCalls("shared") == 1, "concurrent forced and automatic refresh make one provider request")
        let freshContext = ModelContext(fixture.container)
        let saved = try freshContext.fetch(FetchDescriptor<Playlist>()).first { $0.providerID == "shared" }
        expect(saved?.entries.count == 32, "shared refresh returns only after membership is durable in SwiftData")
        expect(activity.status == .completed && activity.estimatedTotal == 32 && activity.progress.phase == .saving,
               "cancelled waiter does not overwrite durable completion or actual snapshot count")
        expect(!activity.claimAutomaticPresentation(), "completed activity never opens an automatic progress sheet")

        let retry = try await fixture.addPlaylist("retry", account: account("one"))
        await service.enqueueTracks(.init(value: [], fails: true), playlistID: "retry")
        do {
            try await fixture.library.refreshAccountPlaylist(retry, context: fixture.context, forceRefresh: false)
            preconditionFailure("Expected fixture provider failure")
        } catch PlaylistProbeError.unavailable { }
        let failed = fixture.library.playlistSyncProgress.activities[retry.localID]!
        if case .failed = failed.status { print("ok: provider failure activity is retained for reopening") }
        else { preconditionFailure("Provider failure must retain a failed activity") }
        await service.enqueueTracks(.init(value: [track(100), track(101)]), playlistID: "retry")
        try await fixture.library.refreshAccountPlaylist(retry, context: fixture.context, forceRefresh: false)
        try await fixture.library.refreshAccountPlaylist(retry, context: fixture.context, forceRefresh: false)
        expect(await service.trackCalls("retry") == 2 && retry.entries.count == 2,
               "failed automatic imports retry; a completed automatic import is reused")
        let retried = fixture.library.playlistSyncProgress.activities[retry.localID]!
        expect(retried.id != failed.id && retried.status == .completed,
               "retry creates a new activity while completed automatic reuse keeps it")
    }

    @MainActor static func sharedAccountListSync() async throws {
        let service = PlaylistFixtureService(.qq)
        let fixture = try PlaylistFixture([.qq: service])
        let user = account("one")
        fixture.sessions.values[.qq] = .init(accountID: user.id, version: 0)
        let gate = PlaylistProbeGate()
        await service.enqueueLists(.init(value: [list("account-list", account: user)], gate: gate), userID: user.userID)
        let first = Task { try await fixture.library.syncAccountPlaylists(accounts: [user], context: fixture.context, forceRefresh: false) }
        try await entered(gate)
        var secondReturned = false
        let second = Task {
            try await fixture.library.syncAccountPlaylists(accounts: [user], context: fixture.context, forceRefresh: false)
            secondReturned = true
        }
        try await Task.sleep(for: .milliseconds(20))
        expect(!secondReturned, "same-account list synchronization joins the pending operation")
        first.cancel()
        await gate.release()
        try await second.value
        try await cancelled(first, "cancelling one list-sync waiter preserves other waiters")
        expect(try fixture.savedPlaylists().map(\.providerID) == ["account-list"], "awaited list sync has already applied its playlist metadata")
        expect(await service.listCalls(user.userID) == 1, "same fingerprint is fetched only once")
        try await fixture.library.syncAccountPlaylists(accounts: [user], context: fixture.context, forceRefresh: false)
        expect(await service.listCalls(user.userID) == 1, "successful automatic account metadata is reused")

        let failedService = PlaylistFixtureService(.qq)
        let retryFixture = try PlaylistFixture([.qq: failedService])
        retryFixture.sessions.values[.qq] = .init(accountID: user.id, version: 0)
        await failedService.enqueueLists(.init(value: [], fails: true), userID: user.userID)
        do {
            try await retryFixture.library.syncAccountPlaylists(accounts: [user], context: retryFixture.context, forceRefresh: false)
            preconditionFailure("Expected fixture metadata failure")
        } catch PlaylistProbeError.unavailable { }
        await failedService.enqueueLists(.init(value: [list("recovered", account: user)]), userID: user.userID)
        try await retryFixture.library.syncAccountPlaylists(accounts: [user], context: retryFixture.context, forceRefresh: false)
        expect(await failedService.listCalls(user.userID) == 2, "failed metadata synchronization can retry automatically")
    }

    @MainActor static func accountSwitchIsolation() async throws {
        let service = PlaylistFixtureService(.qq)
        let fixture = try PlaylistFixture([.qq: service])
        let oldUser = account("old"), newUser = account("new")
        let oldPlaylist = try await fixture.addPlaylist("old-playlist", account: oldUser)
        try await AccountPlaylistImporter.apply([track(700)], to: oldPlaylist, in: fixture.context)
        let oldTracks = PlaylistProbeGate()
        await service.enqueueTracks(.init(value: [track(999)], gate: oldTracks), playlistID: "old-playlist")
        let oldRefresh = Task { try await fixture.library.refreshAccountPlaylist(oldPlaylist, context: fixture.context, forceRefresh: true) }
        try await entered(oldTracks)
        fixture.sessions.values[.qq] = .init(accountID: newUser.id, version: 1)
        await service.enqueueLists(.init(value: [list("new-playlist", account: newUser)]), userID: newUser.userID)
        var switched=false
        let switchTask=Task {
            try await fixture.library.syncAccountPlaylists(accounts:[newUser],context:fixture.context,forceRefresh:false)
            switched=true
        }
        try await Task.sleep(for:.milliseconds(20))
        expect(!switched,"parent deletion joins existing playlist edit lock until obsolete HTTP completes")
        await oldTracks.release()
        try await switchTask.value
        try await cancelled(oldRefresh, "switching accounts cancels the previous account's pending track import")
        expect(try fixture.savedPlaylists().allSatisfy { $0.ownerAccountID == newUser.id }, "old account playlists remain removed after its response arrives")
        let records = try fixture.context.fetch(FetchDescriptor<LocalTrackRecord>())
        expect(!records.contains { $0.title == "Song 999" }, "an old account track response does not even import stale metadata")

        let listsService = PlaylistFixtureService(.qq)
        let listsFixture = try PlaylistFixture([.qq: listsService])
        listsFixture.sessions.values[.qq] = .init(accountID: oldUser.id, version: 0)
        let oldLists = PlaylistProbeGate()
        await listsService.enqueueLists(.init(value: [list("late-old", account: oldUser)], gate: oldLists), userID: oldUser.userID)
        let oldSync = Task { try await listsFixture.library.syncAccountPlaylists(accounts: [oldUser], context: listsFixture.context, forceRefresh: false) }
        try await entered(oldLists)
        listsFixture.sessions.values[.qq] = .init(accountID: newUser.id, version: 1)
        await listsService.enqueueLists(.init(value: [list("current-new", account: newUser)]), userID: newUser.userID)
        try await listsFixture.library.syncAccountPlaylists(accounts: [newUser], context: listsFixture.context, forceRefresh: false)
        await oldLists.release()
        try await cancelled(oldSync, "late playlist-list response from the old account is rejected")
        expect(try listsFixture.savedPlaylists().map(\.providerID) == ["current-new"], "old list completion cannot overwrite the current account")
    }

    @MainActor static func parallelProviders() async throws {
        let qq = PlaylistFixtureService(.qq), netease = PlaylistFixtureService(.netease)
        let fixture = try PlaylistFixture([.qq: qq, .netease: netease])
        let qqUser = account("qq-user"), neteaseUser = account("netease-user", source: .netease)
        fixture.sessions.values[.qq] = .init(accountID: qqUser.id, version: 0)
        fixture.sessions.values[.netease] = .init(accountID: neteaseUser.id, version: 0)
        let slow = PlaylistProbeGate(), fast = PlaylistProbeGate()
        await qq.enqueueLists(.init(value: [list("qq-list", account: qqUser)], gate: slow), userID: qqUser.userID)
        await netease.enqueueLists(.init(value: [list("netease-list", account: neteaseUser)], gate: fast), userID: neteaseUser.userID)
        let operation = Task { try await fixture.library.syncAccountPlaylists(accounts: [qqUser, neteaseUser], context: fixture.context, forceRefresh: false) }
        try await entered(slow)
        try await entered(fast)
        await fast.release()
        for _ in 0..<100 {
            if await netease.completedListCalls(neteaseUser.userID) == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let fastCompleted = await netease.completedListCalls(neteaseUser.userID)
        let slowCompleted = await qq.completedListCalls(qqUser.userID)
        expect(fastCompleted == 1 && slowCompleted == 0, "the fast provider finishes its request while the slow provider is still waiting")
        await slow.release()
        try await operation.value
        expect(try Set(fixture.savedPlaylists().map(\.source)) == Set([CatalogSource.qq, .netease]), "parallel provider responses retain their account/source ownership")
    }

    @MainActor static func modernLibraryStartup() async throws {
        let fixture = try PlaylistFixture([:])
        let playlist = Playlist(source: .mock, providerID: "modern", name: "Modern Library")
        fixture.context.insert(playlist)
        var ids: [UUID] = []
        for index in 0..<100 {
            let record = LocalTrackRecord(matchKey: "modern-\(index)")
            record.title = "Modern Song \(index)"
            record.playCount = index
            let entry = PlaylistEntry(position: index, playlist: playlist)
            entry.record = record
            fixture.context.insert(entry)
            ids.append(record.localID)
        }
        try fixture.context.save()
        try await fixture.library.prepareLibrary(in: fixture.context)
        try await fixture.library.prepareLibrary(in: fixture.context)
        let graph=LibraryReadStore.shared(in:fixture.context).snapshot
        let value=graph.playlistsByID[playlist.localID]!
        expect(value.orderedEntries(in:graph).compactMap(\.recordingID) == ids,
               "modern startup preserves canonical memberships without rebuilding legacy provider rows")
        expect(value.orderedEntries(in:graph).compactMap { $0.recordingID.flatMap { graph.tracksByID[$0]?.playCount } } == Array(0..<100),
               "modern startup preserves entity-owned play counts")
        expect(try fixture.context.fetchCount(FetchDescriptor<Track>()) == 0,
               "modern startup does not recreate disposable provider models")
        try await fixture.library.bootstrap(in: fixture.context)
        let saved = try fixture.savedPlaylists()
        expect(value.entryIDs.count == 100 && saved.contains { $0.kind == .favorites },
               "modern fast path still creates required system collections")
    }

    @MainActor static func destinationMembership() async throws {
        let fixture=try PlaylistFixture([:]);let context=fixture.context
        let first=Playlist(source:.mock,providerID:"first",name:"First",isEditable:true)
        let second=Playlist(source:.mock,providerID:"second",name:"Second",isEditable:true)
        let record=LocalTrackRecord(matchKey:"membership");record.title="Membership"
        context.insert(first);context.insert(second);context.insert(record)
        let entry=PlaylistEntry(position:0,playlist:first);entry.record=record;context.insert(entry)
        try context.save();try await LibraryReadStore.reload(in:context)
        var graph=LibraryReadStore.shared(in:context).snapshot
        let projection=graph.tracksByID[record.localID]!.projection(in:graph)
        expect(fixture.library.eligibleDestinations(for:projection,playlists:[graph.playlistsByID[first.localID]!,graph.playlistsByID[second.localID]!],snapshot:graph).map(\.localID)==[second.localID],
            "canonical published membership excludes existing destination and keeps empty destinations")
        let legacy=Track(source:.qq,providerID:"legacy",playbackID:"legacy",name:"Legacy",duration:200)
        legacy.localRecord=record;context.insert(legacy)
        let legacyEntry=PlaylistEntry(position:0,playlist:second);legacyEntry.track=legacy;context.insert(legacyEntry)
        try context.save();try await LibraryReadStore.reload(in:context);graph=LibraryReadStore.shared(in:context).snapshot
        expect(fixture.library.eligibleDestinations(for:projection,playlists:[graph.playlistsByID[first.localID]!,graph.playlistsByID[second.localID]!],snapshot:graph).isEmpty,
            "legacy variants of canonical recording also exclude duplicate destinations")
        let removedID=legacyEntry.localID
        try await workerWrite(context) { context,engine in
            let target=try context.fetch(FetchDescriptor<PlaylistEntry>()).first {$0.localID==removedID}!
            engine.capture(target);context.delete(target)
        }
        graph=LibraryReadStore.shared(in:context).snapshot
        expect(fixture.library.eligibleDestinations(for:projection,playlists:[graph.playlistsByID[second.localID]!],snapshot:graph).count==1,
            "committed legacy removal updates destination eligibility in the published graph")
        let accountPlaylist=Playlist(source:.qq,providerID:"remote",name:"Remote",ownership:.account,isEditable:true)
        context.insert(accountPlaylist);context.insert(PlaylistEntry(position:0,playlist:accountPlaylist,track:legacy))
        try context.save();try await LibraryReadStore.reload(in:context);graph=LibraryReadStore.shared(in:context).snapshot
        let sameEndpoint=Track(source:.qq,providerID:"legacy",playbackID:"legacy",name:"Alias",duration:200)
        expect(fixture.library.eligibleDestinations(for:sameEndpoint,playlists:[graph.playlistsByID[accountPlaylist.localID]!],snapshot:graph).isEmpty,
            "account membership compares exact provider playback identity for detached rows")
    }

    @MainActor static func settled(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            if ContinuousClock.now >= deadline {print("FAIL: "+message);preconditionFailure(message)}
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    @MainActor static func mutationBoundaries() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-mutation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            FileHandle.standardError.write(Data("\(condition ? "ok" : "FAIL"): \(message)\n".utf8))
            if !condition { failures.append(message) }
        }
        let service = PlaylistFixtureService(.qq)
        let fixture = try PlaylistFixture([.qq: service], diskURL: directory.appendingPathComponent("typed.store"))
        let playlist = try await fixture.addPlaylist("typed", account: account("one"))
        let song = Track(source: .qq, providerID: "909", playbackID: "mid909", providerType: 7,
                         name: "Typed", artistNames: ["Singer"], duration: 200)
        try await fixture.library.add(song, to: playlist, in: fixture.context)
        try await fixture.library.remove(playlist.entries[0], from: playlist, in: fixture.context)
        let calls = await service.mutationCalls()
        check(calls.count == 2 && calls.allSatisfy { $0.id == "909" && $0.type == 7 && $0.playlist == "typed" },
              "ordinary add/remove retain exact providerID and nonzero song type")

        let cancelGate = PlaylistProbeGate(), recoveryGate = PlaylistProbeGate()
        let typedSnapshot = MusicTrackSnapshot(source: .qq, catalogID: "909", playbackID: "mid909", providerType: 7,
            title: "Typed", artists: ["Singer"], album: "", pictureID: nil, lyricID: nil, duration: 200)
        await service.enqueueTracks(.init(value: [typedSnapshot], gate: recoveryGate), playlistID: "typed")
        await service.enqueueMutation("add", response: .init(value: true, gate: cancelGate))
        let cancelledAdd = Task { try await fixture.library.add(song, to: playlist, in: fixture.context) }
        try await entered(cancelGate)
        cancelledAdd.cancel()
        await cancelGate.release()
        var rejectedCancellation = false
        do { try await cancelledAdd.value } catch is CancellationError { rejectedCancellation = true }
        check(rejectedCancellation && playlist.entries.isEmpty,
              "cancelled caller cannot publish a completed remote add into local membership")
        try await entered(recoveryGate)
        await recoveryGate.release()
        try await settled("Cancelled remote add did not converge through account-bound refresh") { playlist.entries.count == 1 }
        check(playlist.entries.first?.resolvedSourceIdentity == "qq:mid909",
              "accepted remote write is reconciled in the original account after caller cancellation")

        let movingService = PlaylistFixtureService(.qq)
        let moving = try PlaylistFixture([.qq: movingService], diskURL: directory.appendingPathComponent("move.store"))
        let from = try await moving.addPlaylist("dir-A", account: account("one"))
        let to = try await moving.addPlaylist("dir-B", account: account("one"))
        try await AccountPlaylistImporter.apply([track(300)], to: from, in: moving.context)
        let originalID = from.entries[0].localID
        await movingService.switchAfterNextAdd()
        var rejectedSwitch = false
        do { try await moving.library.move(from.entries[0], from: from, to: to, in: moving.context) }
        catch is CancellationError { rejectedSwitch = true }
        let moveCalls = await movingService.mutationCalls()
        check(rejectedSwitch && moveCalls.count == 1 && moveCalls[0].session == 0,
              "move never starts source removal or compensation with a replacement session")
        check(from.entries.map(\.localID) == [originalID] && to.entries.isEmpty,
              "session-changing move keeps the old local membership transaction intact")
        // Same playlist edits queue; a cancelled waiter must not cancel the
        // current write or prevent a later independent addition from running.
        let serialService = PlaylistFixtureService(.qq)
        let serial = try PlaylistFixture([.qq: serialService], diskURL: directory.appendingPathComponent("serial.store"))
        let serialList = try await serial.addPlaylist("serial", account: account("one"))
        let firstGate = PlaylistProbeGate()
        await serialService.enqueueMutation("add", response: .init(value: true, gate: firstGate))
        let firstTrack = CatalogSearchImporter.transientTrack(from: track(1))
        let secondTrack = CatalogSearchImporter.transientTrack(from: track(2))
        let thirdTrack = CatalogSearchImporter.transientTrack(from: track(3))
        let first = Task { try await serial.library.add(firstTrack, to: serialList, in: serial.context) }
        try await entered(firstGate)
        let cancelledWaiter = Task { try await serial.library.add(secondTrack, to: serialList, in: serial.context) }
        let third = Task { try await serial.library.add(thirdTrack, to: serialList, in: serial.context) }
        try await Task.sleep(for: .milliseconds(10))
        check(await serialService.mutationCalls().count == 1, "overlapping playlist writes wait without starting a second provider mutation")
        cancelledWaiter.cancel()
        await firstGate.release()
        try await first.value
        try await third.value
        try await cancelled(cancelledWaiter, "cancelled mutation waiter leaves holder and next waiter intact")
        check(Set(serialList.entries.compactMap(\.resolvedSourceIdentity)) == ["qq:track-1", "qq:track-3"],
              "two queued additions preserve both complete memberships")

        // A local playlist deletion is independent of provider credential guards.
        let deletedService = PlaylistFixtureService(.qq)
        let deleted = try PlaylistFixture([.qq: deletedService], diskURL: directory.appendingPathComponent("deleted.store"))
        let deletedList = try await deleted.addPlaylist("deleted", account: account("one"))
        let deletedGate = PlaylistProbeGate()
        await deletedService.enqueueMutation("add", response: .init(value: true, gate: deletedGate))
        let late = Task { try await deleted.library.add(song, to: deletedList, in: deleted.context) }
        try await entered(deletedGate)
        let deletedID=deletedList.localID
        try await workerWrite(deleted.context) { context,engine in
            let target=try context.fetch(FetchDescriptor<Playlist>()).first {$0.localID==deletedID}!
            engine.capture(target);context.delete(target)
        }
        await deletedGate.release()
        try await cancelled(late, "late mutation cannot reinsert a deleted destination")
        let deletedReader = ModelContext(deleted.container)
        check(try deletedReader.fetchCount(FetchDescriptor<Playlist>()) == 0
              && deletedReader.fetchCount(FetchDescriptor<PlaylistEntry>()) == 0,
              "deleted destination and membership stay absent in SQLite")

        // Entry replacement while awaiting a response is a conflicting intent.
        let replacedService = PlaylistFixtureService(.qq)
        let replaced = try PlaylistFixture([.qq: replacedService], diskURL: directory.appendingPathComponent("entry.store"))
        let replacedList = try await replaced.addPlaylist("replaced", account: account("one"))
        try await AccountPlaylistImporter.apply([track(20)], to: replacedList, in: replaced.context)
        let obsoleteEntry = replacedList.entries[0]
        let removeGate = PlaylistProbeGate(), replacedRecovery = PlaylistProbeGate()
        await replacedService.enqueueMutation("remove", response: .init(value: true, gate: removeGate))
        await replacedService.enqueueTracks(.init(value: [track(21)], gate: replacedRecovery), playlistID: "replaced")
        let removeOld = Task { try await replaced.library.remove(obsoleteEntry, from: replacedList, in: replaced.context) }
        try await entered(removeGate)
        try await AccountPlaylistImporter.apply([track(21)], to: replacedList, in: replaced.context)
        let replacementID = replacedList.entries[0].localID
        await removeGate.release()
        try await cancelled(removeOld, "late removal rejects an entry replaced by another import")
        check(replacedList.entries.map(\.localID) == [replacementID], "late removal preserves replacement entry UUID")
        try await entered(replacedRecovery)
        let replacedSync = replacedList.lastSyncedAt
        await replacedRecovery.release()
        try await settled("Replacement refresh did not finish") { replacedList.lastSyncedAt != replacedSync }

        // Ordinary failure rolls back completed remote steps in the same session.
        let compensationService = PlaylistFixtureService(.qq)
        let compensation = try PlaylistFixture([.qq: compensationService], diskURL: directory.appendingPathComponent("compensation.store"))
        let compensationFrom = try await compensation.addPlaylist("from", account: account("one"))
        let compensationTo = try await compensation.addPlaylist("to", account: account("one"))
        try await AccountPlaylistImporter.apply([track(30)], to: compensationFrom, in: compensation.context)
        await compensationService.enqueueMutation("remove", response: .init(value: false, fails: true))
        do {
            try await compensation.library.move(compensationFrom.entries[0], from: compensationFrom, to: compensationTo, in: compensation.context)
            preconditionFailure("Expected second-step provider failure")
        } catch PlaylistProbeError.unavailable { }
        let compensated = await compensationService.mutationCalls()
        check(compensated.map { "\($0.method):\($0.playlist):\($0.session)" } == ["add:to:0", "remove:from:0", "remove:to:0"],
              "ordinary second-step failure compensates only the completed destination write with the original session")
        check(compensationFrom.entries.count == 1 && compensationTo.entries.isEmpty, "provider failure never publishes a half move")

        // The final local save can fail after unrelated UI edits have occurred.
        // The library must restore only its own synchronous membership changes.
        let failureService = PlaylistFixtureService(.qq)
        let failCommit = PlaylistSaveFailure()
        let saving = try PlaylistFixture([.qq: failureService], diskURL: directory.appendingPathComponent("save.store"), writeHooks: .init(beforeSave: {
            if failCommit.enabled { throw PlaylistProbeError.unavailable }
        }))
        let saveList = try await saving.addPlaylist("save", account: account("one"))
        let other = Playlist(source: .mock, providerID: "other", name: "Original", isEditable: true)
        saving.context.insert(other)
        try saving.context.save()
        let saveGate = PlaylistProbeGate(), saveRecovery = PlaylistProbeGate()
        await failureService.enqueueMutation("add", response: .init(value: true, gate: saveGate))
        await failureService.enqueueTracks(.init(value: [typedSnapshot], gate: saveRecovery), playlistID: "save")
        let failedSave = Task { try await saving.library.add(song, to: saveList, in: saving.context) }
        try await entered(saveGate)
        other.name = "Concurrent UI edit"
        failCommit.enabled = true
        await saveGate.release()
        do { try await failedSave.value; preconditionFailure("Expected local commit failure") }
        catch PlaylistProbeError.unavailable { }
        check(saveList.entries.isEmpty && other.name == "Concurrent UI edit", "failed commit rolls back membership while retaining unrelated pending UI edits")
        let saveReader = ModelContext(saving.container)
        let savedOther = try saveReader.fetch(FetchDescriptor<Playlist>()).first { $0.providerID == "other" }
        check(savedOther?.name == "Concurrent UI edit", "concurrent UI edit baseline remains durable after failed membership commit")
        failCommit.enabled = false
        try await entered(saveRecovery)
        await saveRecovery.release()
        try await settled("Failed save recovery never converged") { saveList.entries.count == 1 }
        check(saveList.entries.count == 1, "accepted remote add converges after local save failure")
        // Disk success followed by publication failure is not a failed remote
        // move. Test the real worker afterSaved boundary, not a fake error.
        let injector=PlaylistHandoffInjection(),handoffService=PlaylistFixtureService(.qq)
        let handoff=try PlaylistFixture([.qq:handoffService],diskURL:directory.appendingPathComponent("handoff.store"),
            writeHooks:.init(afterSaved:{await injector.inject()}))
        injector.context=handoff.context
        let hFrom=try await handoff.addPlaylist("handoff-from",account:account("one"))
        let hTo=try await handoff.addPlaylist("handoff-to",account:account("one"))
        try await AccountPlaylistImporter.apply([track(60)],to:hFrom,in:handoff.context)
        let visibleBefore=LibraryReadStore.shared(in:handoff.context).snapshot
        injector.enabled=true
        var committedError=false
        do {try await handoff.library.move(hFrom.entries[0],from:hFrom,to:hTo,in:handoff.context)}
        catch is LibraryCommittedWriteError {committedError=true}
        check(committedError && handoff.context.hasChanges,"durable move with pending publication raises committed-write error and preserves pending edit")
        let committedReader=ModelContext(try ModelContainer(for:Schema(MiuluSchema.models),configurations:[ModelConfiguration(url:directory.appendingPathComponent("handoff.store"),cloudKitDatabase:.none)]))
        let committedLists=try committedReader.fetch(FetchDescriptor<Playlist>())
        check(committedLists.first {$0.localID==hFrom.localID}?.entries.isEmpty==true && committedLists.first {$0.localID==hTo.localID}?.entries.count==1,
            "new container sees successful move despite failed UI publication")
        let hCalls=await handoffService.mutationCalls()
        check(hCalls.map {"\($0.method):\($0.playlist)"}==["add:handoff-to","remove:handoff-from"],
            "committed move never issues reverse remote compensation")
        let visibleAfterFailure=LibraryReadStore.shared(in:handoff.context).snapshot
        check(visibleAfterFailure.playlistsByID[hFrom.localID]?.entryIDs==visibleBefore.playlistsByID[hFrom.localID]?.entryIDs
              && visibleAfterFailure.playlistsByID[hTo.localID]?.entryIDs==visibleBefore.playlistsByID[hTo.localID]?.entryIDs,
            "failed publication retains previous safe immutable membership graph")
        try await Task.sleep(for:.milliseconds(20))
        let hFromCalls=await handoffService.trackCalls("handoff-from"),hToCalls=await handoffService.trackCalls("handoff-to")
        check(hFromCalls==0 && hToCalls==0,
            "committed move never schedules network reconciliation as if it failed")
        try handoff.context.save()
        try await workerWrite(handoff.context) {_,_ in}
        check(hFrom.entries.isEmpty && hTo.entries.count==1 && !handoff.context.hasChanges,
            "recovery publishes committed membership before allowing subsequent write")
        // Let failed best-effort recovery jobs return before deleting fixture files.
        try await Task.sleep(for: .milliseconds(20))
        precondition(failures.isEmpty, "Mutation boundary failures: \(failures.joined(separator: "; "))")
        print("PASS: SQLite playlist mutation endpoint, cancellation and multi-step session boundaries")
    }

    @MainActor static func refreshSessionBoundaries() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-refresh-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let user = account("one")
        let service = PlaylistFixtureService(.qq)
        let admission=PlaylistWorkerGate()
        let fixture = try PlaylistFixture([.qq: service], diskURL: directory.appendingPathComponent("staging.store"),writeHooks:.init(event:admission.event))
        let playlist = try await fixture.addPlaylist("staging", account: user)
        try await AccountPlaylistImporter.apply([track(40)], to: playlist, in: fixture.context)
        let oldID = playlist.entries[0].localID
        let oldSynced = playlist.lastSyncedAt
        admission.arm(.beforeCommitAdmission)
        await service.enqueueTracks(.init(value: (1000..<2000).map { track($0) }), playlistID: "staging")
        let importing = Task { try await fixture.library.refreshAccountPlaylist(playlist, context: fixture.context, forceRefresh: true) }
        let prefix = "elk-account-import:"
        let staged = FetchDescriptor<PlaylistEntry>(predicate: #Predicate {
            $0.playlist == nil && ($0.remoteEntryID?.starts(with: prefix) ?? false)
        })
        try await workerEntered(admission)
        expect(try ModelContext(fixture.container).fetchCount(staged)==0,
            "private staging never becomes durable before the single final commit")
        expect(playlist.entries.map(\.localID) == [oldID], "staging keeps the prior visible membership until atomic commit")
        // This changes the UI-owned account generation after HTTP has returned,
        // during real importer yields; it does not cancel the importing task.
        fixture.sessions.values[.qq] = .init(accountID: user.id, version: 1)
        admission.release()
        try await cancelled(importing, "same-owner session rotation during staging rejects the final commit")
        expect(playlist.entries.map(\.localID) == [oldID] && playlist.remoteTrackCount == 1
               && playlist.lastSyncedAt == oldSynced,
               "rejected staging restores membership, count and sync timestamp")
        let reader = ModelContext(fixture.container)
        let saved = try reader.fetch(FetchDescriptor<Playlist>()).first { $0.providerID == "staging" }
        let stagedCount = try reader.fetchCount(staged)
        expect(saved?.entries.map(\.localID) == [oldID] && stagedCount == 0,
               "SQLite reader sees prior membership and no rejected temporary entries")
        expect(fixture.library.playlistSyncProgress.activities[playlist.localID]?.status == .cancelled,
               "session cancellation is terminal only after rollback and staging cleanup")

        let pendingService = PlaylistFixtureService(.qq)
        let pending = try PlaylistFixture([.qq: pendingService], diskURL: directory.appendingPathComponent("pending.store"))
        let pendingList = try await pending.addPlaylist("pending", account: user)
        let oldGate = PlaylistProbeGate(), newGate = PlaylistProbeGate()
        await pendingService.enqueueTracks(.init(value: [track(50)], gate: oldGate), playlistID: "pending")
        await pendingService.enqueueTracks(.init(value: [track(51)], gate: newGate), playlistID: "pending")
        let old = Task { try await pending.library.refreshAccountPlaylist(pendingList, context: pending.context, forceRefresh: true) }
        try await entered(oldGate)
        let oldActivity = pending.library.playlistSyncProgress.activities[pendingList.localID]!
        pending.sessions.values[.qq] = .init(accountID: user.id, version: 1)
        let readsBeforeReplacement = pending.sessions.reads[.qq, default: 0]
        let fresh = Task { try await pending.library.refreshAccountPlaylist(pendingList, context: pending.context, forceRefresh: true) }
        // The initial account read and registration happen without an await.
        // Seeing this read means the replacement has reached its task.value,
        // so old completion really runs while the new pending slot exists.
        try await settled("Replacement refresh did not register") {
            pending.sessions.reads[.qq, default: 0] > readsBeforeReplacement
        }
        let newActivity = pending.library.playlistSyncProgress.activities[pendingList.localID]!
        expect(newActivity.id != oldActivity.id && newActivity.isRunning,
               "replacement session gets a distinct running activity")
        expect(oldActivity.status == .cancelled && !oldActivity.claimAutomaticPresentation(),
               "retained replaced activity cannot remain running or reopen its old sheet")
        await oldGate.release()
        try await cancelled(old, "same-owner replacement session cancels its prior pending refresh")
        try await entered(newGate)
        expect(pending.library.playlistSyncProgress.activities[pendingList.localID] === newActivity && newActivity.isRunning,
               "late old task cancellation cannot overwrite replacement progress")
        let join = Task { try await pending.library.refreshAccountPlaylist(pendingList, context: pending.context, forceRefresh: true) }
        try await Task.sleep(for: .milliseconds(10))
        expect(await pendingService.trackCalls("pending") == 2, "old refresh cleanup preserves the new session's shared task")
        await newGate.release()
        try await fresh.value
        try await join.value
        expect(pendingList.entries.first?.resolvedSourceIdentity == "qq:track-51",
               "only the replacement session's complete snapshot is published")
        try await pending.library.refreshAccountPlaylist(pendingList, context: pending.context, forceRefresh: false)
        expect(await pendingService.trackCalls("pending") == 2, "same-session automatic refresh reuses completed content")
        pending.sessions.values[.qq] = .init(accountID: user.id, version: 2)
        await pendingService.enqueueTracks(.init(value: [track(52)]), playlistID: "pending")
        try await pending.library.refreshAccountPlaylist(pendingList, context: pending.context, forceRefresh: false)
        expect(await pendingService.trackCalls("pending") == 3 && pendingList.entries.first?.resolvedSourceIdentity == "qq:track-52",
               "same-owner new session invalidates automatic refresh reuse")
        pending.sessions.values[.qq] = nil
        do {
            try await pending.library.refreshAccountPlaylist(pendingList, context: pending.context, forceRefresh: true)
            preconditionFailure("Expected transitional account rejection")
        } catch is CancellationError { }
        expect(await pendingService.trackCalls("pending") == 3,
               "a displayed account without an active session cannot start playlist requests")
        print("PASS: SQLite refresh staging, pending generation and active-session boundaries")
    }

    @MainActor static func listSessionBoundaries() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-list-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let user = account("one")
        var failures: [String] = []
        func check(_ value: Bool, _ message: String) {
            FileHandle.standardError.write(Data("\(value ? "ok" : "FAIL"): \(message)\n".utf8))
            if !value { failures.append(message) }
        }

        let staleService = PlaylistFixtureService(.qq)
        let stale = try PlaylistFixture([.qq: staleService], diskURL: directory.appendingPathComponent("stale.store"))
        let retained = try await stale.addPlaylist("retained", account: user)
        try await AccountPlaylistImporter.apply([track(80)], to: retained, in: stale.context)
        let retainedID = retained.localID, retainedEntryID = retained.entries[0].localID
        let staleGate = PlaylistProbeGate()
        await staleService.enqueueLists(.init(value: [], gate: staleGate), userID: user.userID)
        let old = Task { try await stale.library.syncAccountPlaylists(accounts: [user], context: stale.context, forceRefresh: true) }
        try await entered(staleGate)
        stale.sessions.values[.qq] = .init(accountID: user.id, version: 1)
        await staleGate.release()
        var rejected = false
        do { try await old.value } catch is CancellationError { rejected = true }
        check(rejected, "account list completed under an obsolete same-owner session is rejected")
        let staleReader = ModelContext(stale.container)
        let saved = try staleReader.fetch(FetchDescriptor<Playlist>()).first { $0.localID == retainedID }
        check(saved?.entries.map(\.localID) == [retainedEntryID],
              "obsolete empty account list cannot delete SQLite playlists and memberships")

        let automaticService = PlaylistFixtureService(.qq)
        let automatic = try PlaylistFixture([.qq: automaticService], diskURL: directory.appendingPathComponent("automatic.store"))
        automatic.sessions.values[.qq] = .init(accountID: user.id, version: 0)
        await automaticService.enqueueLists(.init(value: [list("version0", account: user)]), userID: user.userID)
        try await automatic.library.syncAccountPlaylists(accounts: [user], context: automatic.context, forceRefresh: false)
        automatic.sessions.values[.qq] = .init(accountID: user.id, version: 1)
        await automaticService.enqueueLists(.init(value: [list("version1", account: user)]), userID: user.userID)
        try await automatic.library.syncAccountPlaylists(accounts: [user], context: automatic.context, forceRefresh: false)
        let automaticIDs = try automatic.savedPlaylists().map(\.providerID)
        check(await automaticService.listCalls(user.userID) == 2 && automaticIDs == ["version1"],
              "same-owner new session invalidates completed automatic account list reuse")

        let sharedService = PlaylistFixtureService(.qq)
        let shared = try PlaylistFixture([.qq: sharedService], diskURL: directory.appendingPathComponent("shared.store"))
        shared.sessions.values[.qq] = .init(accountID: user.id, version: 0)
        let oldGate = PlaylistProbeGate(), freshGate = PlaylistProbeGate()
        await sharedService.enqueueLists(.init(value: [list("old", account: user)], gate: oldGate), userID: user.userID)
        await sharedService.enqueueLists(.init(value: [list("fresh", account: user)], gate: freshGate), userID: user.userID)
        let oldPending = Task { try await shared.library.syncAccountPlaylists(accounts: [user], context: shared.context, forceRefresh: true) }
        try await entered(oldGate)
        shared.sessions.values[.qq] = .init(accountID: user.id, version: 1)
        var freshStarted = false
        let freshPending = Task {
            freshStarted = true
            try await shared.library.syncAccountPlaylists(accounts: [user], context: shared.context, forceRefresh: true)
        }
        // Both assignment and method entry are MainActor and contain no caller
        // suspension, so this establishes that fresh reached its first await.
        try await settled("New-session list caller did not start") { freshStarted }
        await oldGate.release()
        await freshGate.release()
        var oldRejected = false
        do { try await oldPending.value } catch is CancellationError { oldRejected = true }
        try await freshPending.value
        let sharedIDs = try shared.savedPlaylists().map(\.providerID)
        let sharedCalls = await sharedService.listCalls(user.userID)
        check(oldRejected && sharedCalls == 2 && sharedIDs == ["fresh"],
              "new-session account list request neither joins nor publishes the previous pending response")
        // A list save failure must not leave pending deletes for a later UI save
        // to persist, or roll back unrelated edits made while HTTP was waiting.
        let failureService = PlaylistFixtureService(.qq)
        let failSave = PlaylistSaveFailure()
        let saving = try PlaylistFixture([.qq: failureService], diskURL: directory.appendingPathComponent("save.store"), writeHooks: .init(beforeSave: {
            if failSave.enabled { throw PlaylistProbeError.unavailable }
        }))
        let oldList = try await saving.addPlaylist("old-list", account: user)
        let oldListID = oldList.localID
        try await AccountPlaylistImporter.apply((81..<1081).map { track($0) }, to: oldList, in: saving.context)
        let oldMembership = oldList.orderedEntries.map(\.localID)
        let local = Playlist(source: .mock, providerID: "local", name: "Before", isEditable: true)
        saving.context.insert(local)
        try saving.context.save()
        let transactionContext = ModelContext(saving.container)
        transactionContext.autosaveEnabled = false
        let managedLocal = try transactionContext.fetch(FetchDescriptor<Playlist>()).first { $0.providerID == "local" }!
        let saveGate = PlaylistProbeGate()
        await failureService.enqueueLists(.init(value: [list("new-list", account: user)], gate: saveGate), userID: user.userID)
        let failedSync = Task { try await saving.library.syncAccountPlaylists(accounts: [user], context: transactionContext, forceRefresh: true) }
        try await entered(saveGate)
        managedLocal.name = "Unrelated UI change"
        failSave.enabled = true
        await saveGate.release()
        var failedAsExpected = false
        do { try await failedSync.value } catch PlaylistProbeError.unavailable { failedAsExpected = true }
        let sameContextLists = try transactionContext.fetch(FetchDescriptor<Playlist>())
        check(sameContextLists.contains { $0.localID == oldListID && $0.orderedEntries.map(\.localID) == oldMembership }
              && !transactionContext.hasChanges,
              "failed account list commit leaves the same context intact with no pending deletion")
        // A later unrelated UI save must not leak the failed replacement.
        try transactionContext.save()
        let reopened = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [
            ModelConfiguration(url: directory.appendingPathComponent("save.store"), cloudKitDatabase: .none)
        ])
        let saveReader = ModelContext(reopened)
        let savedLists = try saveReader.fetch(FetchDescriptor<Playlist>())
        check(failedAsExpected && savedLists.contains { $0.localID == oldListID && $0.orderedEntries.map(\.localID) == oldMembership }
              && !savedLists.contains { $0.providerID == "new-list" },
              "failed account list save atomically preserves prior SQLite playlists and memberships")
        check(managedLocal.name == "Unrelated UI change" && savedLists.contains { $0.providerID == "local" && $0.name == "Unrelated UI change" },
              "account list rollback preserves the unrelated UI edit baseline")

        // DTO writers serialize graph changes. These replace historical tests
        // that mutated @Models during foreground preparation: the accepted
        // command must wait and must never touch a retired persistent object.
        let backgroundGate=PlaylistWorkerGate()
        let guardedService=PlaylistFixtureService(.qq)
        let guarded=try PlaylistFixture([.qq:guardedService],diskURL:directory.appendingPathComponent("queued.store"),
            writeHooks:.init(event:backgroundGate.event))
        let guardedList=try await guarded.addPlaylist("guarded",account:user)
        try await AccountPlaylistImporter.apply((0..<1000).map {track($0)},to:guardedList,in:guarded.context)
        let oldValue=guardedList.value,oldGraph=LibraryReadStore.shared(in:guarded.context).snapshot
        backgroundGate.arm(.beforeCommitAdmission)
        await guardedService.enqueueLists(.init(value:[]),userID:user.userID)
        let interruptedSync=Task {try await guarded.library.syncAccountPlaylists(accounts:[user],context:guarded.context,forceRefresh:true)}
        try await workerEntered(backgroundGate)
        check(oldValue.entryIDs.count==1000 && oldGraph.playlistsByID[oldValue.localID]?.entryIDs.count==1000,
            "large account-list deletion leaves old immutable page values readable while private work runs")
        guarded.sessions.values[.qq] = .init(accountID:user.id,version:1)
        backgroundGate.release()
        try await cancelled(interruptedSync,"session rotation during private deletion rejects the single final commit")
        check(guardedList.entries.count==1000,"session change preserves complete original membership")

        backgroundGate.arm(.beforeSave)
        await guardedService.enqueueLists(.init(value:[]),userID:user.userID)
        let deleting=Task {try await guarded.library.syncAccountPlaylists(accounts:[user],context:guarded.context,forceRefresh:true)}
        try await workerEntered(backgroundGate)
        let oldID=oldValue.localID,recordID=guardedList.entries[0].record!.localID
        var membershipStarted=false
        let queuedMembership=Task {
            try await workerWrite(guarded.context) { context,_ in
                guard try context.fetch(FetchDescriptor<Playlist>()).contains(where:{$0.localID==oldID}) else {throw CancellationError()}
            }
            membershipStarted=true
        }
        let queuedMetadata=Task {
            try await workerWrite(guarded.context) { context,engine in
                let record=try context.fetch(FetchDescriptor<LocalTrackRecord>()).first {$0.localID==recordID}!
                engine.capture(record);record.title="Concurrent metadata edit"
            }
        }
        try await Task.sleep(for:.milliseconds(20))
        check(!membershipStarted && !guarded.context.hasChanges,"accepted membership/metadata intents queue without mutating main context during deletion")
        backgroundGate.release();try await deleting.value
        try await cancelled(queuedMembership,"queued command targeting a deleted playlist cancels after fresh ID lookup")
        try await queuedMetadata.value
        let graph=LibraryReadStore.shared(in:guarded.context).snapshot
        check(graph.playlistsByID[oldID]==nil && graph.entriesByID.values.allSatisfy {$0.playlistID != oldID},
            "successful deletion publishes no ghost parent or retired members")
        check(graph.tracksByID[recordID]?.title=="Concurrent metadata edit",
            "queued metadata edit survives because canonical records outlive playlist deletion")
        let reopenedQueued=try ModelContainer(for:Schema(MiuluSchema.models),configurations:[ModelConfiguration(url:directory.appendingPathComponent("queued.store"),cloudKitDatabase:.none)])
        let queuedReader=ModelContext(reopenedQueued)
        check(try queuedReader.fetch(FetchDescriptor<Playlist>()).allSatisfy {$0.localID != oldID},
            "new container confirms queued stale membership did not resurrect deleted playlist")
        check(try queuedReader.fetch(FetchDescriptor<LocalTrackRecord>()).contains {$0.localID==recordID && $0.title=="Concurrent metadata edit"},
            "new container confirms accepted metadata command remains durable after deletion")
        precondition(failures.isEmpty, "List session failures: \(failures.joined(separator: "; "))")
        print("PASS: SQLite account-list session commit, automatic cache and pending boundaries")
    }

    @MainActor static func listTransaction(mode:String) async throws {
        let count=1000,protectedCount=5
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("miulu-list-transaction-\(UUID())")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:directory)}
        let url=directory.appendingPathComponent("store.sqlite"),service=PlaylistFixtureService(.qq)
        let gate=PlaylistWorkerGate(),failure=PlaylistSaveFailure()
        let fixture=try PlaylistFixture([.qq:service],diskURL:url,writeHooks:.init(event:gate.event,beforeSave:{
            if failure.enabled {throw PlaylistProbeError.unavailable}
        }))
        let user=account("one"),old=try await fixture.addPlaylist("old",account:account("one"))
        try await AccountPlaylistImporter.apply((1000..<2000).map {track($0)},to:old,in:fixture.context)
        let oldID=old.localID,oldEntries=old.orderedEntries.map(\.localID)
        let localID=try await workerWrite(fixture.context) { context,engine in
            let target=try context.fetch(FetchDescriptor<Playlist>()).first {$0.localID==oldID}!
            let local=Playlist(source:.mock,providerID:"local",name:"Before",isEditable:true);context.insert(local)
            for old in target.orderedEntries.prefix(5) {
                let entry=PlaylistEntry(position:local.entries.count,playlist:local)
                entry.record=old.record;entry.providerReferenceData=old.providerReferenceData;context.insert(entry)
            }
            engine.capture(local);return local.localID
        }
        let context=fixture.context,read=LibraryReadStore.shared(in:fixture.context)
        let retained=read.snapshot,oldValue=retained.playlistsByID[oldID]!
        let protectedIDs=retained.playlistsByID[localID]!.entryIDs
        let recordID=retained.entriesByID[protectedIDs[0]]!.recordingID!
        let card=PlaylistCardPresentation(),metadata=CatalogLibraryMetadataPresentation(),snapshot=PlaylistLibraryCache()
        expect(await fixture.library.browseCache.load(in:context),"browse cache loaded before mutation")
        expect(fixture.library.browseCache.index?.tracks.count==count,"initial browse membership complete")
        await card.load(playlistID:oldID,in:context)
        expect(card.entryCount==count,"card initially includes every target membership")
        await metadata.load(in:context)
        expect(metadata.value.playlists.contains {$0.id==oldID},"metadata initially includes old playlist")
        expect(await snapshot.snapshot(context:context)?.tracks.count==count,"snapshot initially includes complete membership")
        let http=PlaylistProbeGate()
        await service.enqueueLists(.init(value:[list("replacement",account:user)],gate:http),userID:user.userID)
        let task=Task {try await fixture.library.syncAccountPlaylists(accounts:[user],context:context,forceRefresh:true)}
        try await entered(http)
        let localCopy=try context.fetch(FetchDescriptor<Playlist>()).first {$0.localID==localID}!
        localCopy.name="Concurrent edit" // compatibility baseline, before permit
        gate.arm(.beforeSave);failure.enabled=mode=="failure";await http.release()
        try await workerEntered(gate)
        let beforeContainer=try ModelContainer(for:Schema(MiuluSchema.models),configurations:[ModelConfiguration(url:url,cloudKitDatabase:.none)])
        expect(try ModelContext(beforeContainer).fetchCount(FetchDescriptor<PlaylistEntry>())==count+protectedCount,
            "independent store remains unchanged immediately before actual worker save")
        expect(read.snapshot.playlistsByID[oldID]?.entryIDs==oldEntries,"read graph never publishes private uncommitted deletion")
        gate.release();var failed=false
        do {try await task.value} catch PlaylistProbeError.unavailable {failed=true}
        expect(failed==(mode=="failure"),"requested success/failure outcome was exercised")
        expect(!context.hasChanges,"main context has no leftover changes from worker rollback")
        expect(localCopy.name=="Concurrent edit","unrelated baseline edit survives transaction")
        let graph=read.snapshot
        if mode=="failure" {
            expect(graph.playlistsByID[oldID]?.entryIDs==oldEntries,"failed list retains all original member UUIDs")
            expect(!graph.playlists.contains {$0.providerID=="replacement"},"failed list creates no replacement")
        } else {
            expect(oldValue.entryIDs==oldEntries && retained.playlistsByID[oldID]?.name=="old","retained old page values remain safe after physical parent deletion")
            expect(graph.revision != retained.revision,"genuine receipt publishes a new read revision without fake didSave")
            expect(graph.playlistsByID[oldID]==nil && graph.playlists.contains {$0.providerID=="replacement"},"successful list atomically replaces old playlist")
            expect(graph.entries.count==protectedCount,"successful transaction removes only obsolete memberships")
        }
        expect(graph.playlistsByID[localID]?.entryIDs==protectedIDs,"non-target playlist retains exact member UUIDs")
        expect(await fixture.library.browseCache.load(in:context),"browse cache reload completes after transaction")
        let expected=mode=="failure" ? count:protectedCount
        expect(fixture.library.browseCache.index?.tracks.count==expected,"browse cache reflects exact final membership")
        await metadata.load(in:context)
        expect(metadata.value.playlists.contains(where:{$0.id==oldID})==(mode=="failure"),"metadata cache reflects final old-playlist presence")
        expect(await snapshot.snapshot(context:context)?.tracks.count==expected,"same snapshot cache contains no stale removed memberships")
        await card.load(playlistID:oldID,in:context)
        expect(card.entryCount==(mode=="failure" ? count:0),"same card instance reflects rollback membership or deleted-route empty state")
        expect(graph.playlistIDsByRecordingID[recordID]==(mode=="failure" ? Set([oldID,localID]):Set([localID])),"published inverse membership includes only final playlists")
        try context.save() // must not accidentally replay deleted main-context models
        let reopened=try ModelContainer(for:Schema(MiuluSchema.models),configurations:[ModelConfiguration(url:url,cloudKitDatabase:.none)])
        let reader=ModelContext(reopened),persisted=try reader.fetch(FetchDescriptor<Playlist>())
        expect(persisted.contains {$0.localID==localID && $0.name=="Concurrent edit"},"new container sees unrelated edit baseline")
        if mode=="failure" {
            expect(persisted.contains {$0.localID==oldID && $0.orderedEntries.map(\.localID)==oldEntries},"new container retains complete rollback membership")
        } else {
            expect(!persisted.contains {$0.localID==oldID} && persisted.contains {$0.providerID=="replacement"},"new container sees complete successful replacement")
        }
        expect(persisted.contains {$0.localID==localID && $0.orderedEntries.map(\.localID)==protectedIDs},"reopened store retains non-target memberships")
        expect(try reader.fetchCount(FetchDescriptor<LocalTrackRecord>())==count,"playlist removal never deletes canonical track records")
    }

    @MainActor static func progressStages() async throws {
        let fixture = try PlaylistFixture([:])
        let playlist = try await fixture.addPlaylist("progress", account: account("one"))
        let progress = fixture.library.playlistSyncProgress
        let id = UUID()
        progress.begin(id: id, playlistID: playlist.localID, title: playlist.name, estimatedTotal: nil, isInitialSync: true)
        let activity = progress.activities[playlist.localID]!
        expect(!activity.claimAutomaticPresentation(), "unknown song count does not auto-present")
        let manualStore = PlaylistSyncProgressStore()
        let manualID = UUID(), manualPlaylistID = UUID()
        manualStore.begin(id: manualID, playlistID: manualPlaylistID, title: "Manual", estimatedTotal: nil, isInitialSync: true)
        let manuallyOpened = manualStore.activities[manualPlaylistID]!
        manuallyOpened.markPresented()
        manualStore.fetched(count: 5000, playlistID: manualPlaylistID, id: manualID)
        expect(!manuallyOpened.claimAutomaticPresentation(), "manual presentation before a known count suppresses later automatic reopening")
        progress.update(.init(phase: .preparingEntries, completed: 0, total: 5000), playlistID: playlist.localID, id: id)
        expect(!activity.claimAutomaticPresentation(), "preparation work-unit total is not an automatic song-count threshold")
        progress.fetched(count: 5000, playlistID: playlist.localID, id: id)
        expect(activity.canPresentAutomatically && activity.claimAutomaticPresentation() && !activity.claimAutomaticPresentation(),
               "actual large first snapshot can claim automatic presentation only once")
        var events: [PlaylistSyncProgress] = []
        let songs = (0..<5000).map { track($0) }
        let saveGate=PlaylistWorkerGate();saveGate.arm(.beforeSave)
        let importing=Task {
            try await AccountPlaylistImporter.apply(songs,to:playlist,in:fixture.context,progress:{value in
                events.append(value);progress.update(value,playlistID:playlist.localID,id:id)
            },hooks:.init(event:saveGate.event))
        }
        try await workerEntered(saveGate)
        try await settled("Expected streamed saving progress") {events.last?.phase == .saving}
        expect(activity.isRunning && events.last?.total==nil,
            "prepared members and saving progress never imply terminal success before save")
        let beforeReader=ModelContext(fixture.container)
        expect(try beforeReader.fetch(FetchDescriptor<Playlist>()).first {$0.localID==playlist.localID}!.entries.isEmpty,
            "independent reader still sees prior membership immediately before final save")
        saveGate.release();try await importing.value
        progress.finish(.completed, playlistID: playlist.localID, id: id)
        expect(activity.status == .completed && playlist.entries.count == 5000, "completion follows actual 5000-member commit")
        for phase in [PlaylistSyncProgress.Phase.validating, .organizingTracks, .preparingEntries] {
            let updates = events.filter { $0.phase == phase && $0.total != nil }
            expect(updates.first?.completed == 0 && updates.last?.completed == updates.last?.total,
                   "\(phase) reports real stage start and finished count")
            expect(updates.count < 150, "\(phase) updates are throttled rather than one observation per song")
            expect(zip(updates, updates.dropFirst()).allSatisfy { $0.completed <= $1.completed },
                   "\(phase) counts are monotonic within the phase")
        }
        expect(events.filter { $0.phase == .organizingTracks }.last?.total == 5000,
               "organizing uses actual snapshot count without an overall percentage")
        let completedProgress = activity.progress
        progress.update(.init(phase: .organizingTracks, completed: 1, total: 5000), playlistID: playlist.localID, id: id)
        progress.finish(.cancelled, playlistID: playlist.localID, id: id)
        expect(activity.status == .completed && activity.progress == completedProgress,
               "late updates and terminal attempts cannot change completed activity")

        let nextID = UUID()
        progress.begin(id: nextID, playlistID: playlist.localID, title: playlist.name, estimatedTotal: 5000, isInitialSync: false)
        let next = progress.activities[playlist.localID]!
        progress.fetched(count: 1, playlistID: playlist.localID, id: id)
        progress.update(.init(phase: .saving, completed: 0, total: nil), playlistID: playlist.localID, id: id)
        progress.finish(.failed("old"), playlistID: playlist.localID, id: id)
        expect(next.isRunning && next.progress.phase == .waiting && next.estimatedTotal == 5000,
               "all stale generation callbacks leave new activity untouched")
        expect(!next.claimAutomaticPresentation(), "later refreshes of an already synced playlist remain manual")

        let originalIDs = playlist.orderedEntries.map(\.localID)
        do {
            try await AccountPlaylistImporter.apply([track(6000)], to: playlist, in: fixture.context, progress: {
                progress.update($0, playlistID: playlist.localID, id: nextID)
            }, hooks: .init(beforeSave: {throw PlaylistProbeError.unavailable}))
            preconditionFailure("Expected final save failure")
        } catch PlaylistProbeError.unavailable {
            progress.finish(.failed("fixture"), playlistID: playlist.localID, id: nextID)
        }
        expect(next.progress.phase == .saving,"failed save reached real saving phase before failure")
        let orphans = try ModelContext(fixture.container).fetch(FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.playlist == nil }))
        expect(playlist.orderedEntries.map(\.localID) == originalIDs && orphans.isEmpty,
               "progress-enabled failed commit preserves membership and removes temporary rows")
        expect(next.status == .failed("fixture") && !next.isRunning, "failed state remains available for reopening")
        print("PASS: real 5000-track importer progress, throttling, commit boundary, generation and presentation policy")
    }

    @MainActor static func scenario(_ name:String,_ body:() async throws -> Void) async throws {
        print("SCENARIO: \(name)")
        let watchdog=Task.detached {
            do {try await Task.sleep(for:.seconds(120))} catch {return}
            FileHandle.standardError.write(Data("WATCHDOG: \(name) exceeded 120 seconds\n".utf8))
            fatalError("Account regression scenario exceeded bounded wait")
        }
        defer {watchdog.cancel()}
        try await body()
        print("COMPLETE: \(name)")
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.contains("--apple") {
            try await scenario("appleMusicLibrary") { try await appleMusicLibrary() }
            return
        }
        if CommandLine.arguments.contains("--local-create") {
            try await scenario("menuLibraryAndEditing") { try await menuLibraryAndEditing() }
            try await scenario("localPlaylistCreation") { try await localPlaylistCreation() }
            try await scenario("multiplePlaylistMembership") { try await multiplePlaylistMembership() }
            try await scenario("destinationMembership") { try await destinationMembership() }
            return
        }
        if CommandLine.arguments.contains("--progress") {
            try await scenario("progressStages") {try await progressStages()}
            try await scenario("sharedPlaylistRefresh") {try await sharedPlaylistRefresh()}
            try await scenario("refreshSessionBoundaries") {try await refreshSessionBoundaries()}
            return
        }
        if CommandLine.arguments.contains("--transactions") {
            try await scenario("listTransaction-success") {try await listTransaction(mode:"success")}
            try await scenario("listTransaction-failure") {try await listTransaction(mode:"failure")}
            print("PASS: SQLite list save/rollback, existing UI cache invalidation and durable isolation")
            return
        }
        if CommandLine.arguments.contains("--list-sessions") {
            try await scenario("listSessionBoundaries") {try await listSessionBoundaries()}
            return
        }
        if CommandLine.arguments.contains("--mutations") {
            try await scenario("mutationBoundaries") {try await mutationBoundaries()}
            try await scenario("refreshSessionBoundaries") {try await refreshSessionBoundaries()}
            return
        }
        try await scenario("localPlaylistCreation") {try await localPlaylistCreation()}
        try await scenario("appleMusicLibrary") {try await appleMusicLibrary()}
        try await scenario("multiplePlaylistMembership") {try await multiplePlaylistMembership()}
        try await scenario("destinationMembership") {try await destinationMembership()}
        try await scenario("modernLibraryStartup") {try await modernLibraryStartup()}
        try await scenario("sharedPlaylistRefresh") {try await sharedPlaylistRefresh()}
        try await scenario("sharedAccountListSync") {try await sharedAccountListSync()}
        try await scenario("accountSwitchIsolation") {try await accountSwitchIsolation()}
        try await scenario("parallelProviders") {try await parallelProviders()}
        try await scenario("progressStages") {try await progressStages()}
        try await scenario("mutationBoundaries") {try await mutationBoundaries()}
        try await scenario("refreshSessionBoundaries") {try await refreshSessionBoundaries()}
        try await scenario("listSessionBoundaries") {try await listSessionBoundaries()}
        try await scenario("listTransaction-success") {try await listTransaction(mode:"success")}
        try await scenario("listTransaction-failure") {try await listTransaction(mode:"failure")}
        print("Account playlist lifecycle checks passed (fixture services; in-memory and on-disk SQLite SwiftData).")
    }
}
