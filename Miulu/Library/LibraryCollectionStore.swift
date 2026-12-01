import Foundation
import Observation
import OSLog
import SwiftData

@MainActor
@Observable
final class PlaylistSyncActivity: Identifiable, Equatable {
    enum Status: Equatable {
        case running, completed, cancelled, failed(String)
    }

    let id: UUID
    let playlistID: UUID
    let title: String
    let isInitialSync: Bool
    private(set) var estimatedTotal: Int?
    private(set) var progress = PlaylistSyncProgress(phase: .waiting, completed: 0, total: nil)
    private(set) var status: Status = .running
    @ObservationIgnored private(set) var hasPresentedAutomatically = false

    var isRunning: Bool { status == .running }
    var canPresentAutomatically: Bool {
        isRunning && isInitialSync && (estimatedTotal ?? 0) >= 500 && !hasPresentedAutomatically
    }

    init(id: UUID, playlistID: UUID, title: String, estimatedTotal: Int?, isInitialSync: Bool) {
        self.id = id
        self.playlistID = playlistID
        self.title = title
        self.estimatedTotal = estimatedTotal
        self.isInitialSync = isInitialSync
    }

    nonisolated static func == (lhs: PlaylistSyncActivity, rhs: PlaylistSyncActivity) -> Bool { lhs === rhs }

    func claimAutomaticPresentation() -> Bool {
        guard canPresentAutomatically else { return false }
        markPresented()
        return true
    }

    func markPresented() { hasPresentedAutomatically = true }

    fileprivate func update(_ value: PlaylistSyncProgress) { progress = value }
    fileprivate func fetched(count: Int) { estimatedTotal = count }
    fileprivate func finish(_ value: Status) { status = value }
}

@MainActor
@Observable
final class PlaylistSyncProgressStore {
    // Only starting/replacing an activity changes this dictionary. Progress
    // ticks notify the small view observing that activity, not the library.
    private(set) var activities: [UUID: PlaylistSyncActivity] = [:]

    func begin(id: UUID, playlistID: UUID, title: String, estimatedTotal: Int?, isInitialSync: Bool) {
        // A sheet may still retain the replaced instance until its next render.
        // Retire it as well as the dictionary slot so it cannot auto-present.
        if let previous = activities[playlistID], previous.isRunning { previous.finish(.cancelled) }
        activities[playlistID] = PlaylistSyncActivity(id: id, playlistID: playlistID, title: title,
                                                     estimatedTotal: estimatedTotal, isInitialSync: isInitialSync)
    }

    func update(_ value: PlaylistSyncProgress, playlistID: UUID, id: UUID) {
        guard let activity = current(playlistID: playlistID, id: id) else { return }
        activity.update(value)
    }

    func fetched(count: Int, playlistID: UUID, id: UUID) {
        guard let activity = current(playlistID: playlistID, id: id) else { return }
        activity.fetched(count: count)
    }

    func finish(_ status: PlaylistSyncActivity.Status, playlistID: UUID, id: UUID) {
        guard status != .running, let activity = current(playlistID: playlistID, id: id) else { return }
        activity.finish(status)
    }

    private func current(playlistID: UUID, id: UUID) -> PlaylistSyncActivity? {
        guard let activity = activities[playlistID], activity.id == id, activity.isRunning else { return nil }
        return activity
    }
}

@MainActor
@Observable
final class LibraryCollectionStore {
    nonisolated struct PlaylistAdditionOutcome: Sendable {
        struct Destination: Sendable {
            let playlist: LibraryPlaylistValue
            let addedTrackCounts: [String: Int]
        }
        struct Failure: Sendable {
            let playlistID: UUID
            let title: String
            let message: String
        }
        var destinations: [Destination] = []
        var failures: [Failure] = []
        var addedTrackCount: Int {
            var counts: [String: Int] = [:]
            for destination in destinations {
                counts.merge(destination.addedTrackCounts, uniquingKeysWith: max)
            }
            return counts.values.reduce(0, +)
        }
    }
    nonisolated struct AccountSession: Equatable, Sendable {
        let accountID: String
        let version: UInt64
    }
    nonisolated enum CollectionError: LocalizedError {
        case playlistNotEditable, incompatibleSource, accountServiceUnavailable, missingTrack
        case invalidName, duplicateName, playlistCannotBeDeleted, playlistChanged
        var errorDescription: String? {
            switch self {
            case .playlistNotEditable: "这个歌单不可编辑"
            case .incompatibleSource: "账号歌单只能添加同一音乐来源的歌曲"
            case .accountServiceUnavailable: "这个音乐来源暂不支持账号歌单"
            case .missingTrack: "歌单条目中的歌曲已不存在"
            case .invalidName: "歌单名称不能为空"
            case .duplicateName: "已经有同名的本地歌单"
            case .playlistChanged: "歌单内容已发生变化，请重新打开编辑后再试"
            case .playlistCannotBeDeleted: "系统列表或账号歌单不能在本地删除"
            }
        }
    }

    @ObservationIgnored let snapshotCache = PlaylistLibraryCache()
    @ObservationIgnored let browseCache = LibraryBrowseCache()
    @ObservationIgnored let playlistSyncProgress = PlaylistSyncProgressStore()
    @ObservationIgnored private weak var reconciledContext: ModelContext?
    @ObservationIgnored private let stagingRecovery = AccountPlaylistRecovery()
    @ObservationIgnored private let registry: MusicSourceRegistry
    @ObservationIgnored private let accountSession: @MainActor (CatalogSource) -> AccountSession?
    @ObservationIgnored private let commitTicket: (@MainActor (CatalogSource, AccountSession) -> LibraryCommitTicket?)?
    @ObservationIgnored private let rosterCommitTicket: (@MainActor () -> LibraryCommitTicket)?
    @ObservationIgnored private let writeHooks: LibraryWriteHooks?
    @ObservationIgnored private let mutationLock = LibraryPlaylistMutationLock()
    @ObservationIgnored private var mutationRecoveryLoads: [UUID: (id: UUID, session: AccountSession?, task: Task<Void, Never>)] = [:]
    private static let mutationLogger = Logger(subsystem: "app.eonsen.elk", category: "LibraryMutations")
    @ObservationIgnored private var lastAutomaticAccountSyncFingerprint: [CatalogSource: AccountSession]?
    @ObservationIgnored private var accountSyncGeneration: UInt64 = 0
    @ObservationIgnored private var accountPlaylistSync: (id: UUID, fingerprint: [CatalogSource: AccountSession], task: Task<Void, Error>)?
    @ObservationIgnored private var automaticallyAttemptedPlaylistIDs: Set<UUID> = []
    private struct PlaylistRefreshContext: Equatable {
        let owner: String?
        let session: AccountSession?
    }
    @ObservationIgnored private var automaticPlaylistContexts: [UUID: PlaylistRefreshContext] = [:]
    @ObservationIgnored private var playlistRefreshes: [UUID: (id: UUID, owner: String?, session: AccountSession?, task: Task<Void, Error>)] = [:]
    @ObservationIgnored private var loadingArtistArtworkIDs: Set<UUID> = []

    init(registry: MusicSourceRegistry,
         accountSession: @escaping @MainActor (CatalogSource) -> AccountSession? = { _ in nil },
         commitTicket: (@MainActor (CatalogSource, AccountSession) -> LibraryCommitTicket?)? = nil,
         rosterCommitTicket: (@MainActor () -> LibraryCommitTicket)? = nil,
         writeHooks: LibraryWriteHooks? = nil) {
        self.registry = registry
        self.accountSession = accountSession
        self.commitTicket = commitTicket
        self.rosterCommitTicket = rosterCommitTicket
        self.writeHooks = writeHooks
    }

    private func write<Value: Sendable>(in context: ModelContext, ticket: LibraryCommitTicket? = nil,
        readScope: LibraryReadUpdateScope = .full,
        _ body: @escaping @Sendable (ModelContext, LocalEntityEngine) throws -> Value) async throws -> Value {
        try await CatalogSearchImporter.write(in: context, ticket: ticket, hooks: writeHooks, readScope: readScope, body)
    }

    private func playlistValue(_ id: UUID, in context: ModelContext) throws -> LibraryPlaylistValue {
        guard let value = LibraryReadStore.shared(in: context).snapshot.playlistsByID[id] else { throw CancellationError() }
        return value
    }

    func prepareLibrary(in context: ModelContext) async throws {
        if reconciledContext !== context {
            try await write(in: context) { context, engine in try LibraryCollectionMutation.prepare(in: context, engine: engine) }
            reconciledContext = context
        }
        stagingRecovery.schedule(in: context)
    }

    func bootstrap(in context: ModelContext) async throws {
        let needsPreparation = reconciledContext !== context
        try await write(in: context) { context, engine in
            if needsPreparation { try LibraryCollectionMutation.prepare(in: context, engine: engine) }
            try LibraryCollectionMutation.bootstrap(in: context, engine: engine)
        }
        reconciledContext = context
        stagingRecovery.schedule(in: context)
    }

    func favoritesPlaylist(in context: ModelContext) async throws -> LibraryPlaylistValue {
        let id = try await write(in: context) { context, engine in
            try LibraryCollectionMutation.system(.favorites, in: context, engine: engine).localID
        }
        return try playlistValue(id, in: context)
    }
    func recentPlaylist(in context: ModelContext) async throws -> LibraryPlaylistValue {
        let id = try await write(in: context) { context, engine in
            try LibraryCollectionMutation.system(.recentlyPlayed, in: context, engine: engine).localID
        }
        return try playlistValue(id, in: context)
    }
    func isFavorite(_ track: Track, in context: ModelContext) throws -> Bool {
        let snapshot = LibraryReadStore.shared(in: context).snapshot
        guard let id = track.displayValue?.localID, let current = snapshot.resolve(.track, id: id) else { return false }
        return snapshot.tracksByID[current]?.isFavorite == true
    }
    /// Explicit collection membership is independent of favorites and playlists.
    func saveToLibrary(_ tracks: [Track], in context: ModelContext) async throws {
        let commands = try tracks.map { try CatalogSearchImporter.command(for: $0) }
        try await write(in: context) { context, engine in
            for command in commands {
                let track = try CatalogSearchImporter.materialize(command, in: context, engine: engine)
                guard let record = track.entityRecord else { throw CollectionError.missingTrack }
                engine.capture(record)
                record.isExplicitlySaved = true
            }
        }
    }

    func toggleFavorite(_ selected: Track, in context: ModelContext) async throws {
        let command = try CatalogSearchImporter.command(for: selected)
        let readScope: LibraryReadUpdateScope = command.recordingID == nil ? .full : .systemCollection(.favorites)
        try await write(in: context, readScope: readScope) { context, engine in
            let track = try CatalogSearchImporter.materialize(command, in: context, engine: engine)
            let favorites = try LibraryCollectionMutation.system(.favorites, in: context, engine: engine)
            let entries = favorites.entries.filter { $0.resolvedLibraryIdentity == track.libraryIdentity }
            if entries.isEmpty { LibraryCollectionMutation.append(track, to: favorites, in: context) }
            else {
                for entry in entries {
                    LibraryCollectionMutation.retain(entry, in: favorites, engine: engine)
                    LibraryCollectionMutation.delete(entry, from: favorites, in: context)
                }
            }
            LibraryCollectionMutation.normalize(favorites, in: context, retainingRemovedWith: engine)
        }
    }
    func toggleFavorite(_ selected: LibraryPlaylistValue, in context: ModelContext) async throws {
        let id = selected.localID
        try await write(in: context, readScope: .playlistHeader(id)) { context, engine in
            let playlist = try LibraryCollectionMutation.playlist(id, in: context)
            engine.captureHeader(playlist)
            playlist.isFavorite.toggle()
        }
    }
    @discardableResult
    func recordRecent(_ track: Track, in context: ModelContext, playedAt: Date = .now) async throws -> LibraryPlaylistValue {
        let command = try CatalogSearchImporter.command(for: track)
        return try await recordRecent(command.snapshot, recordingID: command.recordingID, reference: command.reference, in: context, playedAt: playedAt)
    }
    @discardableResult
    func recordRecent(_ snapshot: MusicTrackSnapshot, recordingID: UUID?, reference: CatalogTrackReference?,
                      in context: ModelContext, playedAt: Date) async throws -> LibraryPlaylistValue {
        let command = CatalogSearchImporter.Command(snapshot: snapshot, recordingID: recordingID, reference: reference)
        let readScope: LibraryReadUpdateScope = recordingID == nil ? .full : .systemCollection(.recentlyPlayed)
        let id = try await write(in: context, readScope: readScope) { context, engine in
            let track = try CatalogSearchImporter.materialize(command, in: context, engine: engine)
            let recent = try LibraryCollectionMutation.system(.recentlyPlayed, in: context, engine: engine)
            RecentPlaybackHistory.record(track, in: recent, context: context, playedAt: playedAt)
            return recent.localID
        }
        return try playlistValue(id, in: context)
    }

    func retainTrack(_ snapshot: MusicTrackSnapshot, in context: ModelContext,
                     isCurrent: @escaping @MainActor () -> Bool) async throws -> UUID? {
        _ = LibraryReadStore.shared(in: context)
        return try await LibraryPersistence.withExclusiveAccess(in: context) {
            guard isCurrent() else { return nil }
            let result = try await BackgroundLibraryWriter.write(in: context.container, hooks: writeHooks) { context, engine in
                let track = try CatalogSearchImporter.track(from: snapshot, in: context, engine: engine)
                guard let record = track.entityRecord else { throw CollectionError.missingTrack }
                return record.localID
            }
            try await CatalogSearchImporter.publish(result.receipt, in: context)
            return result.value
        }
    }
    func linkProviderReferences(_ references: [CatalogTrackReference], recordingID: UUID, in context: ModelContext,
                                isCurrent: @escaping @MainActor () -> Bool) async throws {
        _ = LibraryReadStore.shared(in: context)
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            guard isCurrent() else { return }
            let result = try await BackgroundLibraryWriter.write(in: context.container, hooks: writeHooks) { context, engine in
                guard let id = try engine.resolve(.track, id: recordingID, in: context),
                      let record = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == id })).first
                else { throw CollectionError.missingTrack }
                try engine.link(references, to: record)
            }
            try await CatalogSearchImporter.publish(result.receipt, in: context)
        }
    }

    func eligibleDestinations(for track: Track, playlists: [LibraryPlaylistValue], snapshot: LibraryReadSnapshot) -> [LibraryPlaylistValue] {
        playlists.filter { playlist in
            playlist.canAddTracks && !playlist.isSystemCollection && playlist.accepts(track)
                && !Self.contains(track, in: playlist, snapshot: snapshot)
        }
    }
    static func contains(_ track: Track, in playlist: LibraryPlaylistValue, snapshot: LibraryReadSnapshot) -> Bool {
        if playlist.ownership == .local, let requested = track.displayValue?.localID {
            guard let canonical = snapshot.resolve(.track, id: requested) else { return false }
            return snapshot.playlistIDsByRecordingID[canonical]?.contains(playlist.localID) == true
        }
        guard let reference = destinationReference(for: track, playlist: playlist) else { return false }
        return snapshot.playlistIDsByProviderSearchID[reference.searchID]?.contains(playlist.localID) == true
    }
    private static func destinationReference(for track: Track, playlist: LibraryPlaylistValue) -> CatalogTrackReference? {
        if playlist.acceptsMixedSources || track.providerReference.id.source == playlist.source { return track.providerReference }
        return track.providerReferences.first { $0.id.source == playlist.source }
    }

    @discardableResult
    func createLocalPlaylist(name: String, description: String, initialTrack: Track? = nil, artworkReference: String? = nil,
                             in context: ModelContext) async throws -> LibraryPlaylistValue {
        let command = try initialTrack.map { try CatalogSearchImporter.command(for: $0) }
        let id = try await write(in: context) { context, engine in
            let playlist = try LibraryCollectionMutation.createLocalPlaylistWithinAccess(
                name: name, description: description, in: context
            )
            playlist.pictureID = artworkReference
            if let command {
                let track = try CatalogSearchImporter.materialize(command, in: context, engine: engine)
                LibraryCollectionMutation.append(track, to: playlist, in: context)
                LibraryCollectionMutation.normalize(playlist, in: context)
            }
            return playlist.localID
        }
        return try playlistValue(id, in: context)
    }
    /// A public catalog playlist is saved as a local, editable snapshot.
    func saveCatalogPlaylist(_ value: MusicPlaylistSnapshot, tracks: [Track], favorite: Bool,
                             in context: ModelContext) async throws -> LibraryPlaylistValue {
        let key = "miulu-catalog:\(value.id)"
        let commands = try tracks.map { try CatalogSearchImporter.command(for: $0) }
        let id = try await write(in: context) { context, engine in
            let playlist = try context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.providerID == key })).first
                ?? LibraryCollectionMutation.createLocalPlaylistWithinAccess(name: value.title, description: value.subtitle, in: context)
            engine.captureHeader(playlist)
            playlist.providerID = key
            playlist.pictureID = value.artworkURL
            playlist.isFavorite = playlist.isFavorite || favorite
            for command in commands {
                let track = try CatalogSearchImporter.materialize(command, in: context, engine: engine)
                LibraryCollectionMutation.append(track, to: playlist, in: context)
            }
            LibraryCollectionMutation.normalize(playlist, in: context)
            return playlist.localID
        }
        return try playlistValue(id, in: context)
    }

    func updateLocalPlaylist(_ selected: LibraryPlaylistValue, name: String, description: String, in context: ModelContext) async throws {
        let id = selected.localID
        let permit = try await mutationLock.acquire([id]); defer { mutationLock.release(permit) }
        try await write(in: context, readScope: .playlistHeader(id)) { context, engine in
            let playlist = try LibraryCollectionMutation.playlist(id, in: context)
            engine.captureHeader(playlist)
            try LibraryCollectionMutation.updateLocalPlaylistWithinAccess(playlist, name: name, description: description, in: context)
        }
    }
    /// Commit metadata, artwork and entry order together. A stale draft cannot erase new songs.
    func editLocalPlaylist(_ selected: LibraryPlaylistValue, name: String, description: String,
                           artworkReference: String?, updatesArtwork: Bool,
                           originalEntryIDs: [UUID], orderedEntryIDs: [UUID], in context: ModelContext) async throws {
        let id = selected.localID
        let permit = try await mutationLock.acquire([id]); defer { mutationLock.release(permit) }
        try await write(in: context) { context, engine in
            let playlist = try LibraryCollectionMutation.playlist(id, in: context)
            guard playlist.ownership == .local, playlist.kind == .playlist, playlist.isEditable,
                  !playlist.isSystemCollection else { throw CollectionError.playlistNotEditable }
            let entries = playlist.orderedEntries
            guard entries.map(\.localID) == originalEntryIDs,
                  Set(orderedEntryIDs).count == orderedEntryIDs.count,
                  Set(orderedEntryIDs).isSubset(of: Set(originalEntryIDs)) else { throw CollectionError.playlistChanged }
            engine.captureHeader(playlist)
            try LibraryCollectionMutation.updateLocalPlaylistWithinAccess(playlist, name: name, description: description, in: context)
            if updatesArtwork { playlist.pictureID = artworkReference }
            let positions = Dictionary(uniqueKeysWithValues: orderedEntryIDs.enumerated().map { ($0.element, $0.offset) })
            for entry in entries {
                engine.capture(entry)
                if let position = positions[entry.localID] { entry.position = position }
                else {
                    LibraryCollectionMutation.retain(entry, in: playlist, engine: engine)
                    LibraryCollectionMutation.delete(entry, from: playlist, in: context)
                }
            }
            LibraryCollectionMutation.normalize(playlist, in: context)
        }
    }

    func deleteLocalPlaylist(_ selected: LibraryPlaylistValue, in context: ModelContext) async throws {
        let id = selected.localID
        let permit = try await mutationLock.acquire([id]); defer { mutationLock.release(permit) }
        try await write(in: context) { context, engine in
            let playlist = try LibraryCollectionMutation.playlist(id, in: context)
            guard playlist.ownership == .local, playlist.kind == .playlist, !playlist.isSystemCollection, playlist.isEditable
            else { throw CollectionError.playlistCannotBeDeleted }
            LibraryCollectionMutation.deletePlaylist(playlist, in: context, engine: engine)
        }
    }

    private nonisolated struct MutationTarget: Sendable {
        let playlist: LibraryPlaylistValue
        let session: AccountSession?
        let membership: [UUID: Int]
        var id: UUID { playlist.localID }
        var source: CatalogSource { playlist.source }
        var owner: String? { playlist.ownerAccountID }
        var mutationID: String { playlist.remoteMutationID ?? playlist.providerID }
    }
    private struct MutationBinding {
        let playlistID: UUID
        let service: any MusicAccountPlaylistMutationService
        let session: MusicPlaylistMutationContext
    }

    /// A value read after the baseline has committed. No model is retained
    /// across HTTP; the final writer independently resolves and checks the plan.
    private func mutationSnapshot(in context: ModelContext) async throws -> LibraryReadSnapshot {
        _ = LibraryReadStore.shared(in: context)
        return try await LibraryPersistence.withExclusiveAccess(in: context) {
            let snapshot = try await LibraryReadStore.snapshotWithExclusiveAccess(in: context)
            try Task.checkCancellation()
            return snapshot
        }
    }
    private func mutationTarget(_ selected: LibraryPlaylistValue, snapshot: LibraryReadSnapshot) throws -> MutationTarget {
        guard let value = snapshot.playlistsByID[selected.localID], Self.sameIdentity(selected, value) else { throw CancellationError() }
        let session = value.ownership == .account ? accountSession(value.source) : nil
        if value.ownership == .account {
            guard let session, session.accountID == value.ownerAccountID else { throw CancellationError() }
        }
        return MutationTarget(playlist: value, session: session,
            membership: Dictionary(value.orderedEntries(in: snapshot).map { ($0.localID, $0.position) }, uniquingKeysWith: { first, _ in first }))
    }
    private static func sameIdentity(_ a: LibraryPlaylistValue, _ b: LibraryPlaylistValue) -> Bool {
        a.localID == b.localID && a.source == b.source && a.ownership == b.ownership && a.kind == b.kind
            && a.ownerAccountID == b.ownerAccountID && a.providerID == b.providerID
            && a.remoteMutationID == b.remoteMutationID && a.isEditable == b.isEditable
            && a.allowsRemovingTracks == b.allowsRemovingTracks
    }
    private func validateMutationTargets(_ targets: [MutationTarget], in context: ModelContext) throws {
        try Task.checkCancellation()
        let snapshot = LibraryReadStore.shared(in: context).snapshot
        for target in targets {
            guard let current = snapshot.playlistsByID[target.id], Self.sameIdentity(target.playlist, current),
                  Dictionary(current.orderedEntries(in: snapshot).map { ($0.localID, $0.position) }, uniquingKeysWith: { first, _ in first }) == target.membership,
                  current.ownership != .account || accountSession(target.source) == target.session else { throw CancellationError() }
        }
    }
    private func mutationBindings(for targets: [MutationTarget], in context: ModelContext) async throws -> [MutationBinding] {
        var result: [MutationBinding] = []
        for target in targets where target.playlist.ownership == .account {
            try validateMutationTargets(targets, in: context)
            guard let owner = target.owner,
                  let service = registry.accountPlaylistService(for: target.source) as? any MusicAccountPlaylistMutationService,
                  service.source == target.source else { throw CollectionError.accountServiceUnavailable }
            let session = try await service.playlistMutationContext(ownerAccountID: owner)
            try validateMutationTargets(targets, in: context)
            guard session.source == target.source, session.ownerAccountID == owner else { throw CancellationError() }
            result.append(MutationBinding(playlistID: target.id, service: service, session: session))
        }
        try await validateMutation(targets, bindings: result, in: context)
        return result
    }
    private func validateMutation(_ targets: [MutationTarget], bindings: [MutationBinding], in context: ModelContext) async throws {
        try validateMutationTargets(targets, in: context)
        for binding in bindings {
            try await binding.service.validatePlaylistMutationContext(binding.session)
            try validateMutationTargets(targets, in: context)
        }
    }
    private func ticket(for targets: [MutationTarget]) throws -> LibraryCommitTicket {
        if let target = targets.first(where: { $0.playlist.ownership == .account }), let session = target.session {
            guard accountSession(target.source) == session else { throw CancellationError() }
            if let commitTicket {
                guard let ticket = commitTicket(target.source, session) else { throw CancellationError() }
                return ticket
            }
        }
        return LibraryCommitTicket()
    }
    private func commitMutation(_ targets: [MutationTarget], in context: ModelContext,
        _ body: @escaping @Sendable (ModelContext, LocalEntityEngine, [Playlist]) throws -> Void) async throws {
        _ = LibraryReadStore.shared(in: context)
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            try validateMutationTargets(targets, in: context)
            let ticket = try ticket(for: targets)
            defer { ticket.finish() }
            let result = try await BackgroundLibraryWriter.write(in: context.container, ticket: ticket, hooks: writeHooks) { context, engine in
                let playlists = try targets.map { target -> Playlist in
                    let playlist = try LibraryCollectionMutation.playlist(target.id, in: context)
                    guard LibraryCollectionMutation.sameIdentity(target.playlist, playlist),
                          AccountPlaylistImportJob.membershipVersion(of: playlist) == target.membership else { throw CancellationError() }
                    LibraryCollectionMutation.retain(playlist, in: context, engine: engine)
                    return playlist
                }
                try body(context, engine, playlists)
            }
            try await CatalogSearchImporter.publish(result.receipt, in: context)
        }
    }

    func add(_ selected: Track, to playlist: LibraryPlaylistValue, in context: ModelContext) async throws {
        let original = try CatalogSearchImporter.command(for: selected)
        let permit = try await mutationLock.acquire([playlist.localID]); defer { mutationLock.release(permit) }
        let snapshot = try await mutationSnapshot(in: context)
        let target = try mutationTarget(playlist, snapshot: snapshot)
        guard target.playlist.canAddTracks else { throw CollectionError.playlistNotEditable }
        guard target.playlist.accepts(selected) else { throw CollectionError.incompatibleSource }
        guard let endpoint = Self.destinationReference(for: selected, playlist: target.playlist) else { throw CollectionError.incompatibleSource }
        let command = CatalogSearchImporter.Command(snapshot: original.snapshot, recordingID: original.recordingID, reference: endpoint)
        if Self.contains(selected, in: target.playlist, snapshot: snapshot) { return }
        if let id = command.recordingID, snapshot.resolve(.track, id: id) == nil { throw CollectionError.missingTrack }
        let targets = [target], bindings = try await mutationBindings(for: [target], in: context)
        var attempted = false
        do {
            if let binding = bindings.first {
                attempted = true
                try await binding.service.addTrack(id: endpoint.id.providerID, providerType: endpoint.providerType,
                                                  to: target.mutationID, context: binding.session)
            }
            try await validateMutation(targets, bindings: bindings, in: context)
            try await commitMutation(targets, in: context) { context, engine, playlists in
                let track = try CatalogSearchImporter.materialize(command, in: context, engine: engine)
                let playlist = playlists[0]
                guard playlist.canAddTracks, playlist.accepts(track) else { throw CollectionError.playlistNotEditable }
                LibraryCollectionMutation.append(track, to: playlist, in: context)
                LibraryCollectionMutation.normalize(playlist, in: context)
                if playlist.ownership == .account { playlist.remoteTrackCount = playlist.entries.count }
            }
        } catch {
            if attempted, !(error is LibraryCommittedWriteError) { recoverMutation(targets, bindings: bindings, in: context) }
            throw error
        }
    }

    /// Local collections commit an entire album/playlist atomically. Account
    /// collections retain the provider's validated, recoverable write path.
    func add(_ tracks: [Track], to playlist: LibraryPlaylistValue, in context: ModelContext,
             allowingDuplicates: Bool = false) async throws {
        guard !tracks.isEmpty else { return }
        if playlist.ownership == .account {
            for track in tracks {
                try Task.checkCancellation()
                try await add(track, to: playlist, in: context)
            }
            return
        }
        let commands = try tracks.map { try CatalogSearchImporter.command(for: $0) }
        let permit = try await mutationLock.acquire([playlist.localID])
        defer { mutationLock.release(permit) }
        let snapshot = try await mutationSnapshot(in: context)
        let target = try mutationTarget(playlist, snapshot: snapshot)
        guard target.playlist.canAddTracks else { throw CollectionError.playlistNotEditable }
        try await commitMutation([target], in: context) { context, engine, playlists in
            let destination = playlists[0]
            guard destination.canAddTracks else { throw CollectionError.playlistNotEditable }
            for command in commands {
                try Task.checkCancellation()
                let track = try CatalogSearchImporter.materialize(command, in: context, engine: engine)
                LibraryCollectionMutation.append(track, to: destination, in: context, allowingDuplicates: allowingDuplicates)
            }
            LibraryCollectionMutation.normalize(destination, in: context)
        }
    }

    /// Destination picking skips existing songs unless local repeats are requested.
    /// Report each committed destination even if another destination fails.
    func addToPlaylists(_ tracks: [Track], destinations: [LibraryPlaylistValue],
                        in context: ModelContext, allowingDuplicates: Bool = false) async -> PlaylistAdditionOutcome {
        var outcome = PlaylistAdditionOutcome()
        var visited = Set<UUID>()
        for selected in destinations where visited.insert(selected.localID).inserted {
            let before = LibraryReadStore.shared(in: context).snapshot
            guard let playlist = before.playlistsByID[selected.localID], playlist.canAddTracks else {
                outcome.failures.append(.init(playlistID: selected.localID, title: selected.name,
                    message: CollectionError.playlistNotEditable.localizedDescription))
                continue
            }
            let accepted = tracks.filter { playlist.accepts($0) }
            guard !accepted.isEmpty else {
                outcome.failures.append(.init(playlistID: playlist.localID, title: playlist.name,
                    message: CollectionError.incompatibleSource.localizedDescription))
                continue
            }
            let addAgain = allowingDuplicates && playlist.ownership == .local
            let missing = accepted.filter { addAgain || !Self.contains($0, in: playlist, snapshot: before) }
            var failure: Error?
            do { try await add(missing, to: playlist, in: context, allowingDuplicates: addAgain) } catch { failure = error }
            let after = LibraryReadStore.shared(in: context).snapshot
            let updated = after.playlistsByID[playlist.localID] ?? playlist
            func counts(_ entries: [LibraryEntryValue]) -> [String: Int] {
                var result: [String: Int] = [:]
                for entry in entries {
                    let key = entry.recordingID.flatMap { after.resolve(.track, id: $0) }?.uuidString ?? entry.providerReference?.searchID
                    if let key { result[key, default: 0] += 1 }
                }
                return result
            }
            let previous = counts(playlist.orderedEntries(in: before)), current = counts(updated.orderedEntries(in: after))
            let additions = current.reduce(into: [String: Int]()) { result, pair in
                let count = pair.value - previous[pair.key, default: 0]
                if count > 0 { result[pair.key] = count }
            }
            if failure == nil || !additions.isEmpty {
                outcome.destinations.append(.init(playlist: updated, addedTrackCounts: additions))
            }
            if let failure {
                outcome.failures.append(.init(playlistID: playlist.localID, title: playlist.name, message: failure.localizedDescription))
            }
        }
        return outcome
    }

    /// A complete selection is removed; a partial selection is filled in. Local
    /// albums commit in one transaction so a failed save cannot remove half an album.
    func toggle(_ tracks: [Track], in playlist: LibraryPlaylistValue, context: ModelContext) async throws {
        guard !tracks.isEmpty else { return }
        if playlist.ownership == .account {
            let snapshot = try await mutationSnapshot(in: context)
            let target = try mutationTarget(playlist, snapshot: snapshot)
            let complete = tracks.allSatisfy { Self.contains($0, in: target.playlist, snapshot: snapshot) }
            for track in tracks {
                try Task.checkCancellation()
                if complete { try await remove(track, from: target.playlist, in: context) }
                else if !Self.contains(track, in: target.playlist, snapshot: snapshot) {
                    try await add(track, to: target.playlist, in: context)
                }
            }
            return
        }
        let permit = try await mutationLock.acquire([playlist.localID])
        defer { mutationLock.release(permit) }
        let snapshot = try await mutationSnapshot(in: context)
        let target = try mutationTarget(playlist, snapshot: snapshot)
        let missing = tracks.filter { !Self.contains($0, in: target.playlist, snapshot: snapshot) }
        let removing = missing.isEmpty
        guard removing ? target.playlist.canRemoveEntries : target.playlist.canAddTracks else {
            throw CollectionError.playlistNotEditable
        }
        let commands = try missing.map { try CatalogSearchImporter.command(for: $0) }
        let selectedEntries = removing ? tracks.compactMap {
            Self.membershipEntry(for: $0, in: target.playlist, snapshot: snapshot)
        } : []
        let recordingIDs = Set(selectedEntries.compactMap(\.recordingID))
        let entryIDs = Set(target.playlist.orderedEntries(in: snapshot).filter {
            $0.recordingID.map(recordingIDs.contains) == true
        }.map(\.localID))
        try await commitMutation([target], in: context) { context, engine, playlists in
            let destination = playlists[0]
            if removing {
                guard destination.canRemoveEntries else { throw CollectionError.playlistNotEditable }
                for id in entryIDs {
                    try Task.checkCancellation()
                    let entry = try LibraryCollectionMutation.entry(id, in: destination, context: context)
                    LibraryCollectionMutation.delete(entry, from: destination, in: context)
                }
            } else {
                guard destination.canAddTracks else { throw CollectionError.playlistNotEditable }
                for command in commands {
                    try Task.checkCancellation()
                    let track = try CatalogSearchImporter.materialize(command, in: context, engine: engine)
                    LibraryCollectionMutation.append(track, to: destination, in: context)
                }
            }
            LibraryCollectionMutation.normalize(destination, in: context)
        }
    }

    func remove(_ selected: LibraryEntryValue, from playlist: LibraryPlaylistValue, in context: ModelContext) async throws {
        let permit = try await mutationLock.acquire([playlist.localID]); defer { mutationLock.release(permit) }
        let snapshot = try await mutationSnapshot(in: context)
        let target = try mutationTarget(playlist, snapshot: snapshot)
        guard target.playlist.canRemoveEntries else { throw CollectionError.playlistNotEditable }
        guard let entry = snapshot.entriesByID[selected.localID], entry.playlistID == target.id,
              selected.playlistID == target.id, entry.providerReference == selected.providerReference,
              let selectedID = selected.recordingID, let currentID = entry.recordingID,
              let resolvedID = snapshot.resolve(.track, id: selectedID), resolvedID == snapshot.resolve(.track, id: currentID)
        else { throw CancellationError() }
        guard let endpoint = entry.providerReference, let recordingID = entry.recordingID else { throw CollectionError.missingTrack }
        let targets = [target], bindings = try await mutationBindings(for: [target], in: context)
        var attempted = false
        do {
            if let binding = bindings.first {
                attempted = true
                try await binding.service.removeTrack(id: endpoint.id.providerID, providerType: endpoint.providerType,
                                                     from: target.mutationID, context: binding.session)
            }
            try await validateMutation(targets, bindings: bindings, in: context)
            try await commitMutation(targets, in: context) { context, engine, playlists in
                let playlist = playlists[0]
                let live = try LibraryCollectionMutation.entry(entry.localID, in: playlist, context: context)
                guard live.resolvedProviderReference == endpoint,
                      let recordID = try engine.resolve(.track, id: recordingID, in: context), live.record?.localID == recordID
                else { throw CancellationError() }
                LibraryCollectionMutation.delete(live, from: playlist, in: context)
                LibraryCollectionMutation.normalize(playlist, in: context)
                if playlist.ownership == .account { playlist.remoteTrackCount = playlist.entries.count }
            }
        } catch {
            if attempted, !(error is LibraryCommittedWriteError) { recoverMutation(targets, bindings: bindings, in: context) }
            throw error
        }
    }
    func remove(_ track: Track, from playlist: LibraryPlaylistValue, in context: ModelContext) async throws {
        let snapshot = LibraryReadStore.shared(in: context).snapshot
        guard let current = snapshot.playlistsByID[playlist.localID],
              let entry = Self.membershipEntry(for: track, in: current, snapshot: snapshot) else { return }
        try await remove(entry, from: playlist, in: context)
    }

    private static func membershipEntry(for track: Track, in playlist: LibraryPlaylistValue,
                                        snapshot: LibraryReadSnapshot) -> LibraryEntryValue? {
        let id = track.displayValue.flatMap { snapshot.resolve(.track, id: $0.localID) }
        let endpoint = destinationReference(for: track, playlist: playlist)
        return playlist.orderedEntries(in: snapshot).first {
            if playlist.ownership == .local, let id, let recordID = $0.recordingID {
                return snapshot.resolve(.track, id: recordID) == id
            }
            return endpoint != nil && $0.providerReference?.searchID == endpoint?.searchID
        }
    }

    func move(_ selected: LibraryEntryValue, from source: LibraryPlaylistValue, to destination: LibraryPlaylistValue,
              in context: ModelContext) async throws {
        guard source.localID != destination.localID else { return }
        let permit = try await mutationLock.acquire([source.localID, destination.localID]); defer { mutationLock.release(permit) }
        let snapshot = try await mutationSnapshot(in: context)
        let from = try mutationTarget(source, snapshot: snapshot), to = try mutationTarget(destination, snapshot: snapshot)
        // A move needs removal at both ends for rollback after a partial write.
        guard from.playlist.canMoveEntries, to.playlist.canAddTracks, to.playlist.canRemoveEntries else { throw CollectionError.playlistNotEditable }
        guard let entry = snapshot.entriesByID[selected.localID], entry.playlistID == from.id,
              selected.playlistID == from.id, entry.providerReference == selected.providerReference,
              let selectedID = selected.recordingID, let currentID = entry.recordingID,
              let resolvedID = snapshot.resolve(.track, id: selectedID), resolvedID == snapshot.resolve(.track, id: currentID)
        else { throw CancellationError() }
        guard let endpoint = entry.providerReference, let recordingID = entry.recordingID,
              let track = snapshot.displayTrack(id: recordingID, reference: endpoint) else { throw CollectionError.missingTrack }
        guard to.playlist.accepts(track) else { throw CollectionError.incompatibleSource }
        guard to.playlist.acceptsMixedSources || endpoint.id.source == to.source else { throw CollectionError.incompatibleSource }
        let alreadyContains = Self.contains(track, in: to.playlist, snapshot: snapshot)
        let targets = [from, to], bindings = try await mutationBindings(for: [from, to], in: context)
        let sourceBinding = bindings.first { $0.playlistID == from.id }, destinationBinding = bindings.first { $0.playlistID == to.id }
        var added = false, removed = false, attempted = false
        do {
            if let binding = destinationBinding, !alreadyContains {
                attempted = true
                try await binding.service.addTrack(id: endpoint.id.providerID, providerType: endpoint.providerType, to: to.mutationID, context: binding.session)
                added = true
                try await validateMutation(targets, bindings: bindings, in: context)
            }
            if let binding = sourceBinding {
                attempted = true
                try await binding.service.removeTrack(id: endpoint.id.providerID, providerType: endpoint.providerType, from: from.mutationID, context: binding.session)
                removed = true
            }
            try await validateMutation(targets, bindings: bindings, in: context)
            try await commitMutation(targets, in: context) { context, engine, playlists in
                let source = playlists[0], destination = playlists[1]
                let live = try LibraryCollectionMutation.entry(entry.localID, in: source, context: context)
                guard live.resolvedProviderReference == endpoint,
                      let recordID = try engine.resolve(.track, id: recordingID, in: context),
                      let record = live.record, record.localID == recordID else { throw CancellationError() }
                let track = record.projection(reference: endpoint)
                guard destination.accepts(track) else { throw CollectionError.incompatibleSource }
                if !alreadyContains { LibraryCollectionMutation.append(track, to: destination, in: context) }
                LibraryCollectionMutation.delete(live, from: source, in: context)
                LibraryCollectionMutation.normalize(source, in: context)
                LibraryCollectionMutation.normalize(destination, in: context)
                if source.ownership == .account { source.remoteTrackCount = source.entries.count }
                if destination.ownership == .account { destination.remoteTrackCount = destination.entries.count }
            }
        } catch {
            let original = error
            if !(error is CancellationError), !(error is LibraryCommittedWriteError), !Task.isCancelled,
               (try? await validateMutation(targets, bindings: bindings, in: context)) != nil {
                if removed, let binding = sourceBinding {
                    try? await binding.service.addTrack(id: endpoint.id.providerID, providerType: endpoint.providerType, to: from.mutationID, context: binding.session)
                }
                if added, let binding = destinationBinding,
                   (try? await validateMutation(targets, bindings: bindings, in: context)) != nil {
                    try? await binding.service.removeTrack(id: endpoint.id.providerID, providerType: endpoint.providerType, from: to.mutationID, context: binding.session)
                }
            }
            if attempted, !(error is LibraryCommittedWriteError) { recoverMutation(targets, bindings: bindings, in: context) }
            throw original
        }
    }

    private func recoverMutation(_ targets: [MutationTarget], bindings: [MutationBinding], in context: ModelContext) {
        for binding in bindings {
            guard let target = targets.first(where: { $0.id == binding.playlistID }) else { continue }
            automaticallyAttemptedPlaylistIDs.remove(target.id)
            if let pending = mutationRecoveryLoads[target.id] {
                if pending.session == target.session { continue }
                pending.task.cancel()
            }
            let recoveryID = UUID()
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { if self.mutationRecoveryLoads[target.id]?.id == recoveryID { self.mutationRecoveryLoads[target.id] = nil } }
                do {
                    guard self.accountSession(target.source) == target.session,
                          let playlist = LibraryReadStore.shared(in: context).snapshot.playlistsByID[target.id],
                          Self.sameIdentity(target.playlist, playlist) else { return }
                    try await binding.service.validatePlaylistMutationContext(binding.session)
                    guard self.accountSession(target.source) == target.session else { return }
                    try await self.refreshAccountPlaylist(playlist, context: context, forceRefresh: true)
                } catch is CancellationError { }
                catch { Self.mutationLogger.error("Playlist recovery failed: \(error.localizedDescription, privacy: .private)") }
            }
            mutationRecoveryLoads[target.id] = (recoveryID, target.session, task)
        }
    }

    func syncAccountPlaylists(accounts: [MusicSourceAccount], context: ModelContext, forceRefresh: Bool) async throws {
        try Task.checkCancellation()
        let fingerprint = accountSynchronizationSessions()
        guard fingerprint.count == accounts.count, accounts.allSatisfy({ fingerprint[$0.source]?.accountID == $0.id }) else { throw CancellationError() }
        for refresh in playlistRefreshes.values where !fingerprint.values.contains(where: { $0.accountID == refresh.owner && $0 == refresh.session }) {
            refresh.task.cancel()
        }
        if let pending = accountPlaylistSync, pending.fingerprint == fingerprint {
            try await pending.task.value
            try Task.checkCancellation()
            return
        }
        accountPlaylistSync?.task.cancel()
        accountPlaylistSync = nil
        accountSyncGeneration &+= 1
        if !forceRefresh, fingerprint == lastAutomaticAccountSyncFingerprint { return }
        let generation = accountSyncGeneration, id = UUID()
        let task = Task { @MainActor in
            try await self.performAccountPlaylistSync(accounts: accounts, context: context, sessions: fingerprint, generation: generation)
            if self.accountSyncGeneration == generation { self.lastAutomaticAccountSyncFingerprint = fingerprint }
        }
        accountPlaylistSync = (id, fingerprint, task)
        defer { if accountPlaylistSync?.id == id { accountPlaylistSync = nil } }
        try await task.value
        try Task.checkCancellation()
    }
    private func accountSynchronizationSessions() -> [CatalogSource: AccountSession] {
        Dictionary(uniqueKeysWithValues: CatalogSource.allCases.compactMap { source in accountSession(source).map { (source, $0) } })
    }
    private func performAccountPlaylistSync(accounts: [MusicSourceAccount], context: ModelContext,
                                            sessions: [CatalogSource: AccountSession], generation: UInt64) async throws {
        let services = try accounts.map { account -> (MusicSourceAccount, any MusicAccountPlaylistService) in
            guard let service = registry.accountPlaylistService(for: account.source) else { throw CollectionError.accountServiceUnavailable }
            return (account, service)
        }
        let fetched = try await withThrowingTaskGroup(of: (MusicSourceAccount, [MusicPlaylistSnapshot]).self) { group in
            for (account, service) in services { group.addTask { (account, try await service.playlists(for: account)) } }
            var results: [(MusicSourceAccount, [MusicPlaylistSnapshot])] = []
            for try await (account, snapshots) in group {
                guard snapshots.allSatisfy({ $0.source == account.source }) else { throw CollectionError.incompatibleSource }
                results.append((account, snapshots))
            }
            return results
        }
        let snapshot = try await mutationSnapshot(in: context)
        let accountIDs = Set(snapshot.playlists.filter { $0.ownership == .account }.map(\.localID))
        // Parent deletion observes the same playlist -> container lock order as
        // entry editing. HTTP never holds the container's write lease.
        let permit = try await mutationLock.acquire(accountIDs); defer { mutationLock.release(permit) }
        _ = LibraryReadStore.shared(in: context)
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            try Task.checkCancellation()
            guard generation == accountSyncGeneration, accountSynchronizationSessions() == sessions else { throw CancellationError() }
            let ticket = rosterCommitTicket?() ?? LibraryCommitTicket()
            defer { ticket.finish() }
            let result = try await BackgroundLibraryWriter.write(in: context.container, ticket: ticket, hooks: writeHooks) { context, engine in
                let actualIDs = Set(try context.fetch(FetchDescriptor<Playlist>()).filter { $0.ownership == .account }.map(\.localID))
                guard actualIDs == accountIDs else { throw CancellationError() }
                try LibraryCollectionMutation.syncHeaders(fetched, in: context, engine: engine)
            }
            try await CatalogSearchImporter.publish(result.receipt, in: context)
        }
    }

    func refreshAccountPlaylist(_ playlist: LibraryPlaylistValue, context: ModelContext, forceRefresh: Bool) async throws {
        guard playlist.ownership == .account else { return }
        let playlistID = playlist.localID
        let requestContext = PlaylistRefreshContext(owner: playlist.ownerAccountID, session: accountSession(playlist.source))
        guard let session = requestContext.session, session.accountID == requestContext.owner else { throw CancellationError() }
        if let pending = playlistRefreshes[playlistID] {
            if pending.owner == requestContext.owner, pending.session == requestContext.session {
                try await pending.task.value
                try Task.checkCancellation()
                return
            }
            pending.task.cancel()
            playlistRefreshes[playlistID] = nil
        }
        if !forceRefresh, automaticallyAttemptedPlaylistIDs.contains(playlistID), automaticPlaylistContexts[playlistID] == requestContext { return }
        let refreshID = UUID()
        playlistSyncProgress.begin(id: refreshID, playlistID: playlistID, title: playlist.name,
            estimatedTotal: playlist.remoteTrackCount > 0 ? playlist.remoteTrackCount : nil, isInitialSync: playlist.lastSyncedAt == nil)
        let task = Task { @MainActor in
            do {
                let permit = try await self.mutationLock.acquire([playlistID]); defer { self.mutationLock.release(permit) }
                let snapshot = try await self.mutationSnapshot(in: context)
                let target = try self.mutationTarget(playlist, snapshot: snapshot)
                guard target.session == session else { throw CancellationError() }
                guard let service = self.registry.accountPlaylistService(for: target.source) else { throw CollectionError.accountServiceUnavailable }
                self.playlistSyncProgress.update(.init(phase: .fetching, completed: 0, total: nil), playlistID: playlistID, id: refreshID)
                guard let owner = target.owner else { throw CancellationError() }
                let snapshots = try await service.playlistTracks(id: target.playlist.providerID, ownerAccountID: owner)
                try self.validateMutationTargets([target], in: context)
                self.playlistSyncProgress.fetched(count: snapshots.count, playlistID: playlistID, id: refreshID)
                self.playlistSyncProgress.update(.init(phase: .waiting, completed: 0, total: nil), playlistID: playlistID, id: refreshID)
                _ = LibraryReadStore.shared(in: context)
                try await LibraryPersistence.withExclusiveAccess(in: context) {
                    // Baseline pending changes, if any, must participate in the
                    // final version check rather than being overwritten.
                    _ = try await LibraryReadStore.snapshotWithExclusiveAccess(in: context)
                    try self.validateMutationTargets([target], in: context)
                    let ticket = try self.ticket(for: [target])
                    defer { ticket.finish() }
                    let (stream, continuation) = AsyncStream<PlaylistSyncProgress>.makeStream()
                    let consumer = Task { @MainActor in
                        for await value in stream { self.playlistSyncProgress.update(value, playlistID: playlistID, id: refreshID) }
                    }
                    let outcome: BackgroundLibraryWriter.Outcome
                    do {
                        outcome = try await BackgroundLibraryWriter.apply(snapshots, to: playlistID, source: target.source,
                            ownerAccountID: target.owner, in: context.container, ticket: ticket,
                            progress: { @Sendable value in _ = continuation.yield(value) }, hooks: self.writeHooks)
                    } catch {
                        continuation.finish(); await consumer.value
                        throw error
                    }
                    continuation.finish(); await consumer.value
                    switch outcome {
                    case .committed(let receipt):
                        // This handoff is mandatory even if the initiating UI
                        // waiter or account was cancelled after commit admission.
                        try await CatalogSearchImporter.publish(receipt, in: context)
                    }
                }
                self.playlistSyncProgress.finish(.completed, playlistID: playlistID, id: refreshID)
            } catch {
                self.playlistSyncProgress.finish(error is CancellationError || Task.isCancelled ? .cancelled : .failed(error.localizedDescription),
                                                  playlistID: playlistID, id: refreshID)
                throw error
            }
        }
        playlistRefreshes[playlistID] = (refreshID, playlist.ownerAccountID, session, task)
        defer { if playlistRefreshes[playlistID]?.id == refreshID { playlistRefreshes[playlistID] = nil } }
        try await task.value
        automaticallyAttemptedPlaylistIDs.insert(playlistID)
        automaticPlaylistContexts[playlistID] = requestContext
        try Task.checkCancellation()
    }

    func loadArtistArtwork(_ value: LibraryArtistValue, context: ModelContext) async {
        guard value.artworkURL == nil, !loadingArtistArtworkIDs.contains(value.localID),
              value.artworkCheckedAt.map({ Date.now.timeIntervalSince($0) > 3600 }) ?? true else { return }
        let requested = value.localID, providerIDs = value.providerIDs
        loadingArtistArtworkIDs.insert(requested); defer { loadingArtistArtworkIDs.remove(requested) }
        var artwork: (url: String, source: CatalogSource, providerID: String)?
        for id in providerIDs {
            guard !Task.isCancelled else { return }
            guard id.source != .mock, !id.providerID.hasPrefix("search-track:") else { continue }
            let pages = await MusicCatalogService(registry: registry).search(value.name, sources: [id.source], limit: 20)
            guard !Task.isCancelled else { return }
            if let match = pages.flatMap(\.artists).first(where: { $0.source == id.source && $0.providerID == id.providerID && $0.artworkURL != nil }),
               let url = match.artworkURL { artwork = (url, match.source, match.providerID); break }
        }
        let fetched = artwork
        try? await write(in: context) { context, engine in
            guard let id = try engine.resolve(.artist, id: requested, in: context),
                  let record = try context.fetch(FetchDescriptor<LocalArtistRecord>(predicate: #Predicate { $0.localID == id })).first,
                  record.artworkURL == nil, record.providerIDs == providerIDs else { throw CancellationError() }
            engine.capture(record)
            if let fetched {
                record.artworkURL = fetched.url
                record.artworkSourceRaw = fetched.source.rawValue
                record.artworkProviderID = fetched.providerID
            }
            record.artworkCheckedAt = .now
        }
    }
}

/// Synchronous policy inside a fresh private writer. The engine owns every
/// model and retains deletion graphs through save/rollback; only values escape.
private nonisolated enum LibraryCollectionMutation {
    typealias CollectionError = LibraryCollectionStore.CollectionError
    static let favoritesProviderID = "elk-system-favorites"
    static let recentProviderID = "elk-system-recently-played"

    static func playlist(_ id: UUID, in context: ModelContext) throws -> Playlist {
        var query = FetchDescriptor<Playlist>(predicate: #Predicate { $0.localID == id })
        query.fetchLimit = 1
        guard let playlist = try context.fetch(query).first, !playlist.isDeleted else { throw CancellationError() }
        return playlist
    }
    static func entry(_ id: UUID, in playlist: Playlist, context: ModelContext) throws -> PlaylistEntry {
        var query = FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.localID == id })
        query.fetchLimit = 1
        guard let entry = try context.fetch(query).first, !entry.isDeleted, entry.playlist === playlist else { throw CancellationError() }
        return entry
    }
    static func sameIdentity(_ a: LibraryPlaylistValue, _ b: Playlist) -> Bool {
        a.localID == b.localID && a.source == b.source && a.ownership == b.ownership && a.kind == b.kind
            && a.ownerAccountID == b.ownerAccountID && a.providerID == b.providerID
            && a.remoteMutationID == b.remoteMutationID && a.isEditable == b.isEditable
    }
    static func prepare(in context: ModelContext, engine: LocalEntityEngine) throws {
        let hasLegacyRows = try context.fetchCount(FetchDescriptor<Track>()) > 0
            || context.fetchCount(FetchDescriptor<Album>()) > 0 || context.fetchCount(FetchDescriptor<Artist>()) > 0
        if hasLegacyRows { try engine.reconcileLegacyIdentities(in: context, saveChanges: false) }
        for playlist in try context.fetch(FetchDescriptor<Playlist>()) where playlist.kind == .recentlyPlayed {
            retain(playlist, in: context, engine: engine)
            RecentPlaybackHistory.normalize(playlist, in: context)
        }
        if hasLegacyRows { try engine.clearLegacyCache(in: context, identitiesReconciled: true, saveChanges: false) }
    }
    static func bootstrap(in context: ModelContext, engine: LocalEntityEngine) throws {
        _ = try system(.favorites, in: context, engine: engine)
        _ = try system(.recentlyPlayed, in: context, engine: engine)
        for playlist in try context.fetch(FetchDescriptor<Playlist>()) where playlist.ownership == .local && playlist.kind == .playlist {
            retain(playlist, in: context, engine: engine)
            normalize(playlist, in: context)
        }
    }
    static func system(_ kind: PlaylistKind, in context: ModelContext, engine: LocalEntityEngine) throws -> Playlist {
        let playlists = try context.fetch(FetchDescriptor<Playlist>())
        let candidates = playlists.filter { $0.kind == kind && $0.ownership == .local && $0.source == .mock }
        var canonicalFavorites = false
        var favoritesAlreadyNormalized = false
        if kind == .favorites, !context.hasChanges, candidates.count == 1, let candidate = candidates.first {
            let id = candidate.localID
            var descriptor = FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.playlist?.localID == id })
            descriptor.relationshipKeyPathsForPrefetching = [\.record]
            let entries = try context.fetch(descriptor).filter { !$0.isDeleted }
            canonicalFavorites = entries.allSatisfy { entry in
                guard entry.track == nil, let record = entry.record else { return false }
                return !record.isDeleted
            }
            if canonicalFavorites {
                var positions = Set<Int>(), recordings = Set<UUID>()
                favoritesAlreadyNormalized = entries.allSatisfy { entry in
                    guard let record = entry.record, !record.isDeleted else { return false }
                    return (0..<entries.count).contains(entry.position)
                        && positions.insert(entry.position).inserted
                        && recordings.insert(record.localID).inserted
                }
                // Retain the rows whose positions may change through rollback,
                // without faulting every unrelated recording's complete graph.
                engine.retainForTransaction([candidate] + entries.map { $0 as any PersistentModel })
            }
        }
        if !canonicalFavorites {
            for playlist in candidates { retain(playlist, in: context, engine: engine) }
        }
        let isFavorite = kind == .favorites
        let playlist = ensureSystemPlaylist(kind: kind, providerID: isFavorite ? favoritesProviderID : recentProviderID,
            name: isFavorite ? "我喜欢" : "最近播放", descriptionText: isFavorite ? "你收藏的歌曲" : "最近听过的歌曲",
            isEditable: isFavorite, from: playlists, in: context)
        if canonicalFavorites { engine.captureHeader(playlist) }
        else { engine.capture(playlist) }
        if isFavorite {
            // Unique canonical identities with exactly contiguous positions
            // already satisfy normalize. The caller still normalizes after its
            // actual membership edit, including a removal from position zero.
            if !favoritesAlreadyNormalized {
                normalize(playlist, in: context, retainingRemovedWith: canonicalFavorites ? engine : nil)
            }
        }
        else { RecentPlaybackHistory.normalize(playlist, in: context) }
        return playlist
    }

    static func retain(_ playlist: Playlist, in context: ModelContext, engine: LocalEntityEngine) {
        engine.capture(playlist)
        retain(playlist.entries, in: playlist, engine: engine)
    }

    static func retain(_ entry: PlaylistEntry, in playlist: Playlist, engine: LocalEntityEngine) {
        engine.capture(entry)
        retain([entry], in: playlist, engine: engine)
    }

    private static func retain(_ entries: [PlaylistEntry], in playlist: Playlist, engine: LocalEntityEngine) {
        let records = entries.compactMap(\.record)
        for entry in entries {
            _ = entry.localID; _ = entry.position; _ = entry.remoteEntryID
            _ = entry.addedAt; _ = entry.lastPlayedAt; _ = entry.recentPlayCount
            _ = entry.track; _ = entry.playlist; _ = entry.providerReferenceData
        }
        // Fault scalar backing while the graph is still live. Keep strong
        // references through the worker's final save AND rollback.
        for record in records {
            _ = record.localID; _ = record.matchKey; _ = record.title; _ = record.artistNames
            _ = record.albumName; _ = record.duration; _ = record.trackNumber; _ = record.discNumber
            _ = record.genreName; _ = record.addedAt; _ = record.playCount; _ = record.metadataSourceRaw
            _ = record.localStreamURL; _ = record.embeddedLyrics; _ = record.embeddedTranslation
            _ = record.providerReferencesData; _ = record.artworkURL
        }
        var held: [any PersistentModel] = [playlist]
        held.append(contentsOf: entries); held.append(contentsOf: records)
        engine.retainForTransaction(held)
    }
    static func deletePlaylist(_ playlist: Playlist, in context: ModelContext, engine: LocalEntityEngine) {
        retain(playlist, in: context, engine: engine)
        let entries = playlist.entries
        playlist.entries = []
        for entry in entries { context.delete(entry) }
        context.delete(playlist)
    }

    static func syncHeaders(_ fetched: [(MusicSourceAccount, [MusicPlaylistSnapshot])],
                            in context: ModelContext, engine: LocalEntityEngine) throws {
        func accountKey(_ owner: String, _ source: CatalogSource) -> String { "\(source.rawValue):\(owner)" }
        var providerIDs: [String: Set<String>] = [:]
        for (account, snapshots) in fetched { providerIDs[accountKey(account.id, account.source), default: []].formUnion(snapshots.map(\.externalID)) }
        var canonicalByIdentity: [String: Playlist] = [:]
        var discarded: [Playlist] = []
        for playlist in try context.fetch(FetchDescriptor<Playlist>()) where playlist.ownership == .account {
            try engine.checkActive()
            guard let owner = playlist.ownerAccountID, providerIDs[accountKey(owner, playlist.source)]?.contains(playlist.providerID) == true else {
                discarded.append(playlist); continue
            }
            let key = "\(accountKey(owner, playlist.source)):\(playlist.providerID)"
            if let canonical = canonicalByIdentity[key] {
                canonical.isFavorite = canonical.isFavorite || playlist.isFavorite
                discarded.append(playlist)
            } else { canonicalByIdentity[key] = playlist }
        }
        for playlist in discarded { try engine.checkActive(); deletePlaylist(playlist, in: context, engine: engine) }
        for (account, snapshots) in fetched {
            for snapshot in snapshots {
                try engine.checkActive()
                let key = "\(accountKey(account.id, snapshot.source)):\(snapshot.externalID)"
                let playlist: Playlist
                if let matched = canonicalByIdentity[key] { playlist = matched }
                else {
                    playlist = Playlist(source: snapshot.source, providerID: snapshot.externalID, remoteMutationID: snapshot.mutationID,
                        name: snapshot.title, descriptionText: snapshot.subtitle, pictureID: snapshot.artworkURL, kind: snapshot.kind,
                        ownership: .account, ownerAccountID: account.id, isEditable: snapshot.isEditable, remoteTrackCount: snapshot.trackCount)
                    context.insert(playlist)
                    canonicalByIdentity[key] = playlist
                }
                engine.capture(playlist)
                if playlist.name != snapshot.title { playlist.name = snapshot.title }
                if playlist.descriptionText != snapshot.subtitle { playlist.descriptionText = snapshot.subtitle }
                if playlist.pictureID != snapshot.artworkURL { playlist.pictureID = snapshot.artworkURL }
                if playlist.kind != snapshot.kind { playlist.kind = snapshot.kind }
                if playlist.ownership != .account { playlist.ownership = .account }
                if playlist.ownerAccountID != account.id { playlist.ownerAccountID = account.id }
                if playlist.isEditable != snapshot.isEditable { playlist.isEditable = snapshot.isEditable }
                if playlist.allowsRemovingTracks != snapshot.allowsRemovingTracks { playlist.allowsRemovingTracks = snapshot.allowsRemovingTracks }
                if playlist.isFeatured { playlist.isFeatured = false }
                if playlist.remoteTrackCount != snapshot.trackCount { playlist.remoteTrackCount = snapshot.trackCount }
                if playlist.remoteMutationID != snapshot.mutationID { playlist.remoteMutationID = snapshot.mutationID }
            }
        }
    }
    static func createLocalPlaylistWithinAccess(name: String, description: String, in context: ModelContext) throws -> Playlist {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw CollectionError.invalidName }
        let playlists = try context.fetch(FetchDescriptor<Playlist>())
        guard !playlists.contains(where: {
            $0.ownership == .local
                && $0.name.compare(trimmedName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            throw CollectionError.duplicateName
        }

        let localID = UUID()
        let playlist = Playlist(
            localID: localID,
            source: .mock,
            providerID: localID.uuidString,
            name: trimmedName,
            descriptionText: description.trimmingCharacters(in: .whitespacesAndNewlines),
            ownership: .local,
            isEditable: true
        )
        context.insert(playlist)
        return playlist
    }

    static func updateLocalPlaylistWithinAccess(_ playlist: Playlist, name: String, description: String, in context: ModelContext) throws {
        guard playlist.ownership == .local,
              playlist.kind == .playlist,
              !playlist.isSystemCollection,
              playlist.isEditable
        else {
            throw CollectionError.playlistNotEditable
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw CollectionError.invalidName }
        let playlists = try context.fetch(FetchDescriptor<Playlist>())
        guard !playlists.contains(where: {
            $0.localID != playlist.localID
                && $0.ownership == .local
                && $0.name.compare(
                    trimmedName,
                    options: [.caseInsensitive, .diacriticInsensitive]
                ) == .orderedSame
        }) else {
            throw CollectionError.duplicateName
        }

        playlist.name = trimmedName
        playlist.descriptionText = description.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
    }

    static func ensureSystemPlaylist(
        kind: PlaylistKind,
        providerID: String,
        name: String,
        descriptionText: String,
        isEditable: Bool,
        from playlists: [Playlist],
        in context: ModelContext
    ) -> Playlist {
        let candidates = playlists.filter {
            $0.kind == kind && $0.ownership == .local && $0.source == .mock
        }
        let canonical = candidates.min(by: { $0.createdAt < $1.createdAt })
            ?? Playlist(
                source: .mock,
                providerID: providerID,
                name: name,
                descriptionText: descriptionText,
                kind: kind,
                ownership: .local,
                isEditable: isEditable
            )
        if candidates.isEmpty { context.insert(canonical) }

        canonical.providerID = providerID
        canonical.name = name
        canonical.descriptionText = descriptionText
        canonical.pictureID = nil
        canonical.kind = kind
        canonical.ownership = .local
        canonical.ownerAccountID = nil
        canonical.isEditable = isEditable
        canonical.isFeatured = false
        canonical.remoteMutationID = nil
        canonical.remoteTrackCount = 0

        merge(candidates.filter { $0 !== canonical }, into: canonical, in: context)
        return canonical
    }

    static func merge(
        _ duplicates: [Playlist],
        into canonical: Playlist,
        in context: ModelContext
    ) {
        guard !duplicates.isEmpty else { return }
        canonical.isFavorite = canonical.isFavorite
            || duplicates.contains(where: \.isFavorite)
        var knownIDs = Set(canonical.entries.compactMap { $0.resolvedSourceIdentity })
        for duplicate in duplicates {
            for entry in duplicate.orderedEntries {
                guard let trackID = entry.resolvedSourceIdentity else {
                    context.delete(entry)
                    continue
                }
                if canonical.kind == .recentlyPlayed || knownIDs.insert(trackID).inserted {
                    entry.playlist = canonical
                } else {
                    context.delete(entry)
                }
            }
            context.delete(duplicate)
        }
    }

    static func append(
        _ track: Track,
        to playlist: Playlist,
        in context: ModelContext,
        allowingDuplicates: Bool = false
    ) {
        let alreadyPresent = contains(track, in: playlist)
        guard !alreadyPresent || allowingDuplicates && playlist.ownership == .local && !playlist.isSystemCollection else { return }
        let entry = PlaylistEntry(
            position: playlist.entries.count,
            playlist: playlist,
            track: track
        )
        entry.isIntentionalDuplicate = alreadyPresent
        context.insert(entry)
    }

    static func entries(for track: Track, in playlist: Playlist) -> [PlaylistEntry] {
        playlist.entries.filter { playlist.ownership == .local ? $0.resolvedLibraryIdentity == track.libraryIdentity : $0.resolvedSourceIdentity == track.sourceIdentity }
    }

    static func contains(_ track: Track, in playlist: Playlist) -> Bool {
        let isLocal = playlist.ownership == .local
        let identity = isLocal ? track.libraryIdentity : track.sourceIdentity
        if isLocal, let record = track.identityRecord,
           let context = record.modelContext, playlist.modelContext === context {
            // The inverse relationships cover canonical and unmigrated legacy
            // memberships. Cost follows this recording's memberships rather
            // than the size of every candidate destination playlist.
            let matches: (PlaylistEntry) -> Bool = {
                $0.playlist?.localID == playlist.localID && $0.resolvedLibraryIdentity == identity
            }
            return record.entries.contains(where: matches)
                || record.variants.contains { $0.playlistEntries.contains(where: matches) }
        }
        // Detached catalog rows and account playlists still compare provider
        // identity; two endpoints of one recording need not be interchangeable.
        return playlist.entries.contains {
            isLocal ? $0.resolvedLibraryIdentity == identity : $0.resolvedSourceIdentity == identity
        }
    }

    static func delete(
        _ entry: PlaylistEntry,
        from playlist: Playlist,
        in context: ModelContext
    ) {
        playlist.entries.removeAll { $0 === entry }
        entry.playlist = nil
        context.delete(entry)
    }

    static func normalize(_ playlist: Playlist, in context: ModelContext,
                          retainingRemovedWith engine: LocalEntityEngine? = nil) {
        var seen = Set<String>()
        var valid: [PlaylistEntry] = []
        for entry in playlist.orderedEntries {
            let identity = playlist.ownership == .local ? entry.resolvedLibraryIdentity : entry.resolvedSourceIdentity
            let intentional = entry.isIntentionalDuplicate && playlist.ownership == .local && !playlist.isSystemCollection
            guard let identity, intentional || seen.insert(identity).inserted else {
                if let engine { retain(entry, in: playlist, engine: engine) }
                delete(entry, from: playlist, in: context)
                continue
            }
            valid.append(entry)
        }
        for (position, entry) in valid.enumerated() {
            if entry.position != position { entry.position = position }
        }
    }

    static func trimAndNormalizeRecent(
        _ playlist: Playlist,
        in context: ModelContext
    ) {
        RecentPlaybackHistory.normalize(playlist, in: context)
    }

}

/// Serialize only overlapping playlist edits, including a two-playlist move.
/// Waiting cancellation never cancels the caller currently holding a permit.
@MainActor
private final class LibraryPlaylistMutationLock {
    private struct Waiter {
        let id: UUID
        let playlists: Set<UUID>
        let continuation: CheckedContinuation<UUID, Error>
    }
    private var owners: [UUID: Set<UUID>] = [:]
    private var waiters: [Waiter] = []

    func acquire(_ playlists: Set<UUID>) async throws -> UUID {
        let id = UUID()
        let permit: UUID = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UUID, Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: id, playlists: playlists, continuation: continuation))
                resumeAvailable()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
        do { try Task.checkCancellation(); return permit }
        catch { release(permit); throw error }
    }

    func release(_ id: UUID) {
        owners[id] = nil
        resumeAvailable()
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        resumeAvailable()
    }

    private func resumeAvailable() {
        var occupied = Set(owners.values.flatMap { $0 })
        var remaining: [Waiter] = []
        for waiter in waiters {
            if occupied.isDisjoint(with: waiter.playlists) {
                owners[waiter.id] = waiter.playlists
                waiter.continuation.resume(returning: waiter.id)
            } else { remaining.append(waiter) }
            // Later overlapping requests cannot pass an earlier queued move.
            occupied.formUnion(waiter.playlists)
        }
        waiters = remaining
    }
}
