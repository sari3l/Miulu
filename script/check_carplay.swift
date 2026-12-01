import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}

private nonisolated final class SavedChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: CarPlayLibraryChanges?
    func record(_ notification: Notification) { lock.withLock { latest = CarPlayLibraryChanges(notification) } }
    var value: CarPlayLibraryChanges? { lock.withLock { latest } }
}

private actor CarPlayDiscoveryFixture: MusicDiscoveryLoading {
    nonisolated let sources: [CatalogSource] = [.qq, .netease, .joox]
    nonisolated let albumSources: [CatalogSource] = [.qq]
    private var feeds: [MusicDiscoveryRequest: MusicDiscoveryFeed] = [:]
    private var calls: [MusicDiscoveryRequest: Int] = [:]
    private var active = 0
    private(set) var peak = 0
    static let diagnostic = "provider invalid response: https://private.invalid?credential=secret"

    func setFeed(_ feed: MusicDiscoveryFeed, for request: MusicDiscoveryRequest) { feeds[request] = feed }
    func count(_ request: MusicDiscoveryRequest) -> Int { calls[request, default: 0] }

    func load(_ request: MusicDiscoveryRequest) async throws -> MusicDiscoveryFeed {
        calls[request, default: 0] += 1
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(20))
        guard let feed = feeds[request] else { throw MusicServiceError.requestFailed(Self.diagnostic) }
        return feed
    }
}

@main struct CarPlayProbe {
    @MainActor static func main() async throws {
        await checkDiscoveryPresentation()
        var connection: UUID? = UUID()
        let firstConnection = connection!
        var presentations = 0
        let prepared = CarPlayPlaybackPresentation.completion(for: firstConnection,
            currentConnection: { connection }, present: { presentations += 1 })
        connection = nil
        prepared()
        precondition(presentations == 0, "Disconnected CarPlay must ignore a late queue preparation")
        connection = UUID()
        prepared()
        precondition(presentations == 0, "A reconnected CarPlay must ignore an old connection's preparation")
        let reconnected = CarPlayPlaybackPresentation.completion(for: connection!,
            currentConnection: { connection }, present: { presentations += 1 })
        reconnected()
        precondition(presentations == 1, "Only the current connected selection may present Now Playing")
        print("PASS: CarPlay preparation callbacks respect disconnect/reconnect identity")
        func check(_ value: Bool, _ message: String = "Check failed") {
            if !value { FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)) }
            precondition(value, message)
        }
        func entry(_ position: Int, _ record: LocalTrackRecord, playlist: Playlist? = nil) -> PlaylistEntry {
            let entry = PlaylistEntry(position: position, playlist: playlist)
            entry.record = record
            return entry
        }
        let configuration = ProcessInfo.processInfo.environment["CARPLAY_PROBE_SQLITE_PATH"]
            .map { ModelConfiguration(url: URL(fileURLWithPath: $0)) }
            ?? ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [configuration])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let changes = SavedChanges()
        let observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: context, queue: nil) {
            changes.record($0)
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let favorites = Playlist(source: .mock, providerID: "favorites", name: "我喜欢", kind: .favorites)
        let recent = Playlist(source: .mock, providerID: "recent", name: "最近播放", kind: .recentlyPlayed)
        let local = Playlist(source: .mock, providerID: "local", name: "开车听")
        let account = Playlist(source: .qq, providerID: "account", name: "账号歌单", ownership: .account)
        let playlists = [favorites, recent, local, account]
        for playlist in playlists { context.insert(playlist) }
        func track(_ id: String) throws -> LocalTrackRecord {
            let value = LocalTrackRecord(matchKey: id)
            value.title = id; value.duration = 180
            value.providerReferencesData = try JSONEncoder().encode([
                CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: id),
                    playbackID: id, providerType: nil, lyricID: nil, duration: 180)
            ])
            context.insert(value)
            return value
        }
        let saved = try track("Saved"), historyOnly = try track("History"), cached = try track("Cached")
        let favorite = try track("Favorite"), remote = try track("Remote")
        precondition(cached.entries.isEmpty)
        for (playlist, records) in [(local, [saved, saved]), (favorites, [favorite, saved]),
                                   (recent, [historyOnly, saved]), (account, [remote])] {
            for (position, record) in records.enumerated() { context.insert(entry(position, record, playlist: playlist)) }
        }
        try await publish(context)
        let cache = CarPlayLibrarySnapshotCache()
        func update(force: Bool = false) async throws -> CarPlayLibrarySnapshot? {
            try await cache.update(context: context, force: force)
        }
        let snapshot = try await update()!
        check(Set(snapshot.tracks.map(\.name)) == ["Saved", "Favorite", "Remote"],
              "Only saved membership belongs in CarPlay, never search cache or history-only tracks")
        check(snapshot.tracks.count == 3, "Duplicate playlist membership must not duplicate songs")
        check(Set(snapshot.favorites.map(\.name)) == ["Favorite", "Saved"])
        check(snapshot.recent.map(\.name) == ["History", "Saved"], "Preserve recent ordering")
        check(Set(snapshot.playlists.map(\.localID)) == [local.localID, account.localID],
              "Show local and account playlists, without duplicating system collections")
        let empty = CarPlayLibrarySnapshot()
        check(empty.tracks.isEmpty && empty.favorites.isEmpty && empty.recent.isEmpty && empty.playlists.isEmpty)
        for index in 0..<150 { context.insert(entry(index + 2, try track("Long-\(index)"), playlist: local)) }
        try await publish(context)
        check(try await update()!.tracks.count == 153, "UI limits must not truncate the source playback collection")
        let initialBuild = cache.buildCount
        try context.save()
        check(try await update() == nil, "A save without DTO publication must not rebuild the car UI")
        let stagedRecord = try track("Staged")
        for index in 0..<64 { context.insert(entry(index, stagedRecord)) }
        try context.save()
        let stageChanges = changes.value!
        check(!stageChanges.unknown, "Actual SwiftData save identifiers must be recognized")
        check(!cache.requiresReload(after: stageChanges, in: context), "Unpublished staging notifications keep the current read revision")
        check(try await update() == nil && cache.buildCount == initialBuild)
        check(try await update(force: true)?.tracks.count == 153 && cache.buildCount == initialBuild,
              "Explicit redraw reuses the cached revision")
        try await LibraryReadStore.reload(in: context)
        check(cache.requiresReload(after: stageChanges, in: context), "A new published revision passes the notification gate")
        check(try await update()?.tracks.count == 153, "Published unowned staging records remain invisible")
        let retained = try await update(force: true)!
        local.name = "新的歌单名"
        saved.title = "Renamed"
        check(try await update() == nil && retained.tracks.contains { $0.name == "Saved" },
              "Unpublished metadata leaves retained DTO display values unchanged")
        try await publish(context)
        let renamed = try await update()!
        check(renamed.playlists.contains { $0.name == "新的歌单名" })
        check(renamed.tracks.contains { $0.name == "Renamed" }, "Published header and track edits invalidate the cache")
        let record = try track("Visible")
        context.insert(entry(200, record, playlist: local))
        try await publish(context)
        check(cache.requiresReload(after: changes.value!, in: context), "New published membership must pass the notification gate")
        check(try await update()?.tracks.contains { $0.name == "Visible" } == true)
        let projectedBuild = cache.buildCount
        context.insert(entry(300, record))
        try context.save()
        check(!cache.requiresReload(after: changes.value!, in: context))
        check(try await update() == nil && cache.buildCount == projectedBuild,
              "Unpublished staging membership does not rebuild projections")
        try await LibraryReadStore.reload(in: context)
        check(try await update()?.tracks.count == 154, "Published staging membership does not add a duplicate")
        context.insert(entry(2, record, playlist: favorites))
        try await publish(context)
        check(try await update()?.favorites.contains { $0.name == "Visible" } == true)
        recent.orderedEntries.first!.position = 5
        try await publish(context)
        check(try await update()?.recent.first?.name == "Renamed", "Published recent ordering remains live")
        let artist = LocalArtistRecord(matchKey: "favorite-artist")
        context.insert(artist); artist.isFavorite = true
        try await publish(context)
        check(try await update() != nil, "Artist-only favorites refresh recommendations on publication")
        artist.name = "New artist name"
        try await publish(context)
        check(try await update() != nil, "Artist metadata edits refresh recommendations")
        artist.isFavorite = false
        try await publish(context)
        check(try await update() != nil, "Removing an artist favorite refreshes recommendations")
        let album = LocalAlbumRecord(matchKey: "favorite-album")
        context.insert(album); album.isFavorite = true; album.artist = artist
        try await publish(context)
        check(try await update() != nil, "Album-only favorites refresh recommendations")
        let newAlbumArtist = LocalArtistRecord(matchKey: "replacement-album-artist")
        newAlbumArtist.name = "Replacement album artist"
        context.insert(newAlbumArtist); album.artist = newAlbumArtist
        try await publish(context)
        check(try await update() != nil, "Changing a favorite album's artist invalidates recommendation inputs")
        newAlbumArtist.name = "Updated replacement artist"
        try await publish(context)
        check(try await update() != nil, "Favorite album artist metadata remains current after reassignment")
        let unknown = CarPlayLibraryChanges(Notification(name: ModelContext.didSave))
        check(!cache.requiresReload(after: unknown, in: context), "Unknown saves cannot bypass the DTO publication boundary")
        check(CarPlayLibrarySnapshotCache().requiresReload(after: stageChanges, in: context), "An uninitialized cache must refresh")
        check(cache.requiresReload(after: stageChanges, in: ModelContext(container)), "A different context must refresh")
        // Favorites retains its selected endpoint independently of the library.
        let canonical = LocalTrackRecord(matchKey: "cross-provider")
        canonical.title = "Cross provider"
        let qqReference = CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: "cross-qq"),
            playbackID: "cross-qq", providerType: nil, lyricID: nil, duration: 180)
        let neteaseReference = CatalogTrackReference(id: .init(source: .netease, kind: .track, providerID: "cross-ne"),
            playbackID: "cross-ne", providerType: nil, lyricID: nil, duration: 180)
        canonical.providerReferencesData = try JSONEncoder().encode([qqReference, neteaseReference])
        context.insert(canonical)
        let localCanonical = entry(400, canonical, playlist: local)
        localCanonical.providerReferenceData = try JSONEncoder().encode(neteaseReference)
        let favoriteCanonical = entry(400, canonical, playlist: favorites)
        favoriteCanonical.providerReferenceData = try JSONEncoder().encode(qqReference)
        context.insert(localCanonical); context.insert(favoriteCanonical)
        account.pictureID = "https://example.invalid/direct-cover.jpg"
        try await publish(context)
        let legacy = PersistentCarPlayOracle(entries: try context.fetch(FetchDescriptor<PlaylistEntry>()), playlists: playlists)
        let asyncSnapshot = try await update(force: true)!
        check(asyncSnapshot.tracks.map(\.sourceIdentity) == legacy.tracks.map(\.sourceIdentity), "DTO selection retains legacy library source/identity/order")
        check(asyncSnapshot.favorites.map(\.sourceIdentity) == legacy.favorites.map(\.sourceIdentity),
              "Favorites retains its endpoint instead of borrowing the global endpoint")
        check(asyncSnapshot.recent.map(\.sourceIdentity) == legacy.recent.map(\.sourceIdentity))
        check(asyncSnapshot.playlistCards[local.localID]?.count == local.orderedTracks.count, "Card count preserves duplicate membership")
        check(asyncSnapshot.playlistCards[account.localID]?.artwork == account.pictureID, "Playlist artwork takes priority over its first song")
        let cancelled = Task { try await cache.update(context: context, force: true) }
        cancelled.cancel()
        do { _ = try await cancelled.value; check(false, "A pre-cancelled cached redraw must not publish") }
        catch is CancellationError { }
        let originalContextBuild = cache.buildCount
        let otherContext = ModelContext(container)
        check(try await cache.update(context: otherContext, force: true)?.tracks.count == legacy.tracks.count)
        check(cache.buildCount == originalContextBuild + 1, "Context replacement does not reuse another context's cache key")
        let restored = try await cache.update(context: context, force: true)!
        check(cache.buildCount == originalContextBuild + 2)
        check(restored.tracks.allSatisfy { $0.modelContext == nil && $0.entityRecord == nil && $0.displayValue != nil },
              "DTO projections retain no persistent context or canonical record")
        check(restored.playlists.map(\.localID) == legacy.playlists.map(\.localID), "Context switching preserves immutable playlist identities")
        // Race checks run unconditionally as correctness tests; no timing metrics.
        var started = false
        let late = Task { @MainActor in started = true; return try await cache.update(context: otherContext, force: true) }
        while !started { await Task.yield() }
        let latest = try await cache.update(context: context, force: true)
        do { _ = try await late.value; check(false, "A late old-context capture must be rejected") }
        catch is CancellationError { }
        check(latest?.tracks.count == legacy.tracks.count)
        started = false
        let disconnected = Task { @MainActor in started = true; return try await cache.update(context: otherContext, force: true) }
        while !started { await Task.yield() }
        cache.cancel()
        do { _ = try await disconnected.value; check(false, "Disconnect invalidates pending capture") }
        catch is CancellationError { }
        let newPlaylist = Playlist(source: .mock, providerID: "during-capture", name: "During capture")
        context.insert(newPlaylist)
        try await publish(context)
        let published = try await cache.update(context: context, force: true)!
        check(published.playlists.contains { $0.providerID == "during-capture" }, "Retry after cancellation uses the newest committed read revision")
        context.delete(newPlaylist)
        try await publish(context)
        check(try await cache.update(context: context, force: true)?.playlists.contains { $0.providerID == "during-capture" } == false)
        check(published.playlists.contains { $0.providerID == "during-capture" }, "Physical deletion cannot invalidate previously retained DTOs")
        print("PASS: CarPlay canonical membership, deduplication, account/source endpoints, independent favorite endpoint, recent order, headers/artwork, detached DTOs, publication invalidation, cancellation/retry, generation and disconnect")
    }

    @MainActor private static func publish(_ context: ModelContext) async throws {
        try context.save()
        try await LibraryReadStore.reload(in: context)
    }

    @MainActor private static func checkDiscoveryPresentation() async {
        let fixture = CarPlayDiscoveryFixture()
        let store = MusicDiscoveryStore(service: fixture)
        let kind = MusicDiscoveryFeedKind.playlists
        let request = MusicDiscoveryRequest(source: .qq, kind: kind)
        func notice() -> CarPlayFeedPresentation.Notice? {
            CarPlayFeedPresentation.notice(for: store.sectionStatus(for: kind), title: kind.title)
        }
        precondition(notice()?.canRetry == false, "Initial or still-pending providers show one loading notice")
        await CarPlayFeedPresentation.reload(kind, using: store)
        let failure = notice()
        precondition(failure?.canRetry == true)
        precondition(failure?.detail == "暂时无法加载，请稍后重试",
                     "All failed providers produce one generic notice without their diagnostics")
        precondition(store.state(for: request).errorMessage == CarPlayDiscoveryFixture.diagnostic,
                     "Keep technical error in diagnostic state, outside the presentation")
        let peak = await fixture.peak
        precondition(peak == 3, "One retry must concurrently reload every supported source")
        for source in fixture.sources {
            let count = await fixture.count(.init(source: source, kind: kind))
            precondition(count == 1)
        }

        let playlist = MusicPlaylistSnapshot(source: .qq, externalID: "public", title: "Playlist",
            subtitle: "", artworkURL: nil, trackCount: 1, ownerAccountID: "", isEditable: false)
        await fixture.setFeed(.init(playlists: [playlist]), for: request)
        await CarPlayFeedPresentation.reload(kind, using: store)
        precondition(notice() == nil, "Usable cards hide all provider-local failures")
        precondition(store.state(for: .init(source: .netease, kind: kind)).errorMessage != nil)
        store.state(for: request).errorMessage = CarPlayDiscoveryFixture.diagnostic
        store.state(for: request).isLoading = true
        precondition(notice() == nil, "Cached cards also win over refresh loading/errors")
        store.state(for: request).isLoading = false

        let albumRequest = MusicDiscoveryRequest(source: .qq, kind: .newAlbums)
        await fixture.setFeed(.init(), for: albumRequest)
        await CarPlayFeedPresentation.reload(.newAlbums, using: store)
        let empty = CarPlayFeedPresentation.notice(for: store.sectionStatus(for: .newAlbums), title: "新专辑上架")
        precondition(empty?.canRetry == true && empty?.detail == "轻点重新加载")
        let qqAlbumCalls = await fixture.count(albumRequest)
        let neteaseAlbumCalls = await fixture.count(.init(source: .netease, kind: .newAlbums))
        let jooxAlbumCalls = await fixture.count(.init(source: .joox, kind: .newAlbums))
        precondition(qqAlbumCalls == 1 && neteaseAlbumCalls == 0 && jooxAlbumCalls == 0,
                     "Retry only the sources that support this shelf kind")

        typealias State = CarPlayFeedPresentation.SourceState
        let failed = State(hasContent: false, isWaiting: false, error: CarPlayDiscoveryFixture.diagnostic)
        let pending = State(hasContent: false, isWaiting: true, error: nil)
        let ready = State(hasContent: true, isWaiting: false, error: nil)
        let doneEmpty = State(hasContent: false, isWaiting: false, error: nil)
        func accountNotice(_ states: [State]) -> CarPlayFeedPresentation.Notice? {
            CarPlayFeedPresentation.notice(for: CarPlayFeedPresentation.status(states), title: "广播",
                                           errors: states.compactMap(\.error))
        }
        precondition(accountNotice([failed, ready]) == nil)
        precondition(accountNotice([ready, pending]) == nil)
        precondition(accountNotice([failed, pending])?.canRetry == false,
                     "Do not declare the whole feed unavailable while another provider is pending")
        precondition(accountNotice([failed, failed])?.detail == "暂时无法加载，请稍后重试")
        precondition(accountNotice([failed, doneEmpty])?.canRetry == true)
        precondition(accountNotice([doneEmpty, doneEmpty])?.detail == "轻点重新加载")
        for error in [MusicServiceError.loginRequired, .loginExpired] {
            let login = State(hasContent: false, isWaiting: false, error: error.localizedDescription)
            let value = accountNotice([failed, login])
            precondition(value?.canRetry == true && value?.detail?.contains("在 iPhone 上登录") == true,
                         "Retain actionable login guidance instead of hiding account failures")
            precondition(value?.detail?.contains("credential") == false)
        }
        precondition(CarPlayFeedPresentation.failureDetail(errors: [CarPlayDiscoveryFixture.diagnostic])
                     == "暂时无法加载，请稍后重试")
        print("PASS: CarPlay shared discovery status/one notice, partial and cached success, pending sources, all-failure/empty retry, supported-source concurrent retry, private error boundary and actionable login guidance")
    }
}


/// Frozen persistent-model oracle copied from the pre-DTO library selection.
/// It deliberately does not call LibraryReadDerivation or DTO projection helpers.
@MainActor private struct PersistentCarPlayOracle {
    let tracks: [Track]
    let favorites: [Track]
    let recent: [Track]
    let playlists: [Playlist]
    init(entries: [PlaylistEntry], playlists: [Playlist]) {
        func selected(_ entries: [PlaylistEntry]) -> [Track] {
            var unique: [String: (track: Track, date: Date, entryID: UUID)] = [:]
            for entry in entries {
                guard let playlist = entry.playlist,
                      playlist.kind == .playlist || playlist.kind == .favorites,
                      let track = entry.resolvedTrack else { continue }
                let identity = track.libraryIdentity
                if let previous = unique[identity] {
                    let priority = CatalogSourcePriority.weight(track.source)
                    let oldPriority = CatalogSourcePriority.weight(previous.track.source)
                    guard priority > oldPriority || (priority == oldPriority &&
                        (entry.addedAt < previous.date || (entry.addedAt == previous.date && entry.localID.uuidString < previous.entryID.uuidString))) else { continue }
                }
                unique[identity] = (track, entry.addedAt, entry.localID)
            }
            return unique.values.map(\.track).sorted {
                let comparison = $0.name.localizedStandardCompare($1.name)
                return comparison == .orderedSame ? $0.localID.uuidString < $1.localID.uuidString : comparison == .orderedAscending
            }
        }
        tracks = selected(entries)
        favorites = selected(entries.filter { $0.playlist?.kind == .favorites })
        recent = playlists.first { $0.kind == .recentlyPlayed && $0.ownership == .local }?.orderedTracks ?? []
        self.playlists = playlists.filter { !$0.isSystemCollection }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.localID.uuidString < $1.localID.uuidString : comparison == .orderedAscending
        }
    }
}
