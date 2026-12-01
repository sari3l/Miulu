import Foundation
import SwiftData

// Navigation cases consumed by the real related-artist model.
enum Route { case artist(UUID), catalogArtist(MusicArtistSnapshot) }

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

@main struct PlaylistPresentationProbe {
    @MainActor static func main() async throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let playlist = Playlist(source: .qq, providerID: "fixture", name: "Fixture", ownership: .account)
        context.insert(playlist)
        for number in 0..<1000 {
            let record = LocalTrackRecord(matchKey: "fixture-\(number)")
            record.title = String(format: "Song %04d", 1000 - number)
            record.artistNames = ["Artist"]
            record.duration = Double(number + 1)
            let reference = CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: "\(number)"),
                                                 playbackID: "\(number)", providerType: nil, lyricID: nil, duration: record.duration)
            record.providerReferencesData = try JSONEncoder().encode([reference])
            let entry = PlaylistEntry(position: number, playlist: playlist)
            entry.record = record
            entry.providerReferenceData = try JSONEncoder().encode(reference)
            context.insert(entry)
        }
        try await publish(context)
        // Warm SwiftData relationship faults equally before comparing projection work.
        for entry in playlist.orderedEntries { _ = entry.resolvedTrack }
        // The previous detail body: full queue + filtering + graph-producing comparator + visible queue.
        let oldQueue = playlist.orderedTracks
        let oldVisible = playlist.orderedEntries.filter { $0.resolvedTrack != nil }.sorted {
            let left = $0.resolvedTrack!, right = $1.resolvedTrack!
            return left.name.compare(right.name, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == .orderedAscending
        }.compactMap(\.resolvedTrack)
        precondition(oldQueue.count == 1000 && oldVisible.first?.name == "Song 0001")
        let presentation = PlaylistTrackPresentation()
        await presentation.load(playlistID: playlist.localID, context: context)
        precondition(presentation.rows.count == 1000, "Full playlist projects without truncation")
        let firstTrack = presentation.rows[0].track
        for _ in 0..<30 {
            _ = presentation.sourceKey(playlistID: playlist.localID, context: context)
            _ = presentation.orderKey(query: "", favoritesOnly: false, field: .playlistOrder, descending: false)
            _ = presentation.tracks; _ = presentation.visibleRows; _ = presentation.visibleTracks; _ = presentation.relatedArtists
            await presentation.load(playlistID: playlist.localID, context: context)
        }
        precondition(presentation.buildCount == 1 && presentation.rows[0].track === firstTrack)
        let request = presentation.orderKey(query: "", favoritesOnly: false,
                                               field: .title, descending: false)
        await presentation.order(request)
        precondition(presentation.visibleRows.first?.track.name == "Song 0001")
        let filtered = presentation.orderKey(query: "Song 010", favoritesOnly: false,
                                                field: .duration, descending: true)
        await presentation.order(filtered)
        precondition(presentation.visibleRows.count == 10)
        precondition(presentation.visibleRows.map { $0.track.displayDuration } == (892...901).reversed().map(Double.init))
        let entry = playlist.orderedEntries[0]
        let record = entry.record!
        precondition(entry.resolvedLibraryIdentity == entry.resolvedTrack?.libraryIdentity)
        precondition(entry.resolvedSourceIdentity == entry.resolvedTrack?.sourceIdentity)
        let unpublishedKey = presentation.sourceKey(playlistID: playlist.localID, context: context)
        record.title = "Updated"
        await presentation.load(playlistID: playlist.localID, context: context)
        precondition(presentation.rows[0].track.name != "Updated" && presentation.sourceKey(playlistID: playlist.localID, context: context) == unpublishedKey, "Unpublished models cannot mutate DTO projections")
        try await publish(context)
        await presentation.load(playlistID: playlist.localID, context: context)
        precondition(presentation.rows[0].track.name == "Updated" && presentation.buildCount == 2)
        record.title = "Updated during cancelled reload"
        try await publish(context)
        let interruptedRefresh = Task { @MainActor in
            await presentation.load(playlistID: playlist.localID, context: context)
        }
        await Task.yield()
        interruptedRefresh.cancel()
        await interruptedRefresh.value
        await presentation.load(playlistID: playlist.localID, context: context)
        precondition(presentation.rows[0].track.name == "Updated during cancelled reload",
                     "A cancelled metadata rebuild must remain retryable even before revision changes")
        let favorites = Playlist(source: .mock, providerID: "favorites", name: "Favorites", kind: .favorites)
        let favorite = PlaylistEntry(position: 0, playlist: favorites)
        favorite.record = record
        context.insert(favorite)
        try await publish(context)
        await presentation.load(playlistID: playlist.localID, context: context)
        let favoriteRequest = presentation.orderKey(query: "", favoritesOnly: true,
                                                       field: .playlistOrder, descending: false)
        await presentation.order(favoriteRequest)
        precondition(presentation.visibleRows.map(\.id) == [entry.localID])
        let builds = presentation.buildCount
        await presentation.load(playlistID: playlist.localID, context: context)
        precondition(presentation.buildCount == builds, "Repeated loads reuse the published favorite revision")
        entry.position = 2_000
        try await publish(context)
        await presentation.load(playlistID: playlist.localID, context: context)
        precondition(presentation.rows.last?.id == entry.localID, "Position edits invalidate cached order without reading every position for the task ID")
        entry.position = 0
        try await publish(context)
        await presentation.load(playlistID: playlist.localID, context: context)
        precondition(presentation.rows.first?.id == entry.localID)
        let removed = playlist.orderedEntries[1]
        playlist.entries.removeAll { $0 === removed }
        context.delete(removed)
        try await publish(context)
        await presentation.load(playlistID: playlist.localID, context: context)
        precondition(presentation.rows.count == 999)
        let second = Playlist(source: .qq, providerID: "other", name: "Other", ownership: .account)
        let otherEntry = PlaylistEntry(position: 0, playlist: second)
        otherEntry.record = record
        otherEntry.providerReferenceData = entry.providerReferenceData
        context.insert(otherEntry)
        try await publish(context)
        await presentation.load(playlistID: second.localID, context: context)
        precondition(presentation.loadedPlaylistID == second.localID && presentation.rows.count == 1)
        let legacy = Track(source: .netease, providerID: "legacy", playbackID: "legacy", name: "Legacy", duration: 200)
        let legacyEntry = PlaylistEntry(position: 0, track: legacy)
        precondition(legacyEntry.resolvedLibraryIdentity == legacy.libraryIdentity)
        precondition(legacyEntry.resolvedSourceIdentity == legacy.sourceIdentity)
        try await checkDerivedState(context: context, playlist: playlist, presentation: presentation)
        try await checkLocalDetails(context: context, playlist: playlist)
        print("PASS: complete DTO projection, reusable rows, detached scalar ordering/filtering, rename/remove/source/favorite invalidation, lightweight membership identity")
    }

    @MainActor static func publish(_ context: ModelContext) async throws {
        try context.save()
        try await LibraryReadStore.reload(in: context)
    }

    @MainActor static func checkLocalDetails(context: ModelContext, playlist: Playlist) async throws {
        let artistRecord = LocalArtistRecord(matchKey: "detail-artist")
        artistRecord.name = "Detail Artist"
        let albums = (0..<10).map { index in
            let album = LocalAlbumRecord(matchKey: "detail-album-\(index)")
            album.title = "Album \(index)"
            album.releaseDate = Date(timeIntervalSince1970: Double(index))
            album.artist = artistRecord
            return album
        }
        context.insert(artistRecord)
        for (index, entry) in playlist.orderedEntries.enumerated() {
            let record = entry.record!
            record.artists = [artistRecord]
            record.album = albums[index / 100]
            record.trackNumber = 100 - index % 100
            record.addedAt = Date(timeIntervalSince1970: Double(index))
        }
        try await publish(context)
        let presentation = LocalLibraryDetailPresentation()
        await presentation.load(artistID: artistRecord.localID, includesAlbums: true, context: context)
        let artist = presentation.artist!
        precondition(presentation.tracks.count == 999 && presentation.albums.count == 10)
        precondition(presentation.albums.first?.name == "Album 9")
        precondition(presentation.tracks.first?.addedAt == Date(timeIntervalSince1970: 998))
        let tracksByID = Dictionary(uniqueKeysWithValues: presentation.tracks.map { ($0.localID, $0) })
        precondition(presentation.albumQueues.values.flatMap { $0 }.allSatisfy { tracksByID[$0.localID] === $0 }, "Album and artist queues reuse the same projections")
        for _ in 0..<30 { await presentation.load(artistID: artistRecord.localID, includesAlbums: true, context: context) }
        precondition(presentation.artist === artist && presentation.buildCount == 1)
        artistRecord.name = "Renamed Artist"
        try await publish(context)
        await presentation.load(artistID: artistRecord.localID, includesAlbums: true, context: context)
        precondition(presentation.artist?.name == "Renamed Artist" && presentation.buildCount == 2)
        await presentation.load(artistID: artistRecord.localID, includesAlbums: false, context: context)
        precondition(presentation.tracks.count == 999 && presentation.albums.isEmpty)
        let added = LocalTrackRecord(matchKey: "new-artist-member")
        added.title = "New artist member"
        added.artists = [artistRecord]
        context.insert(added)
        try await publish(context)
        await presentation.load(artistID: artistRecord.localID, includesAlbums: false, context: context)
        precondition(presentation.tracks.count == 1000, "Inverse membership insertion invalidates artist detail")
        context.delete(added)
        try await publish(context)
        await presentation.load(artistID: artistRecord.localID, includesAlbums: false, context: context)
        precondition(presentation.tracks.count == 999, "Inverse membership deletion invalidates artist detail")
        let album = albums[0]
        let fullAlbumIDs = [
            CatalogEntityID(source: .qq, kind: .album, providerID: "detail-qq-album"),
            CatalogEntityID(source: .netease, kind: .album, providerID: "detail-netease-album")
        ]
        album.providerReferencesData = try JSONEncoder().encode(fullAlbumIDs)
        try await publish(context)
        await presentation.load(albumID: album.localID, context: context)
        precondition(presentation.tracks.count == 100)
        precondition(presentation.tracks.map(\.trackNumber) == Array(1...100))
        precondition(Set(presentation.fullAlbums.map(\.id)) == Set(fullAlbumIDs),
                     "Local album detail must expose every provider destination for its full-album button")
        let track = album.tracks.first!
        track.title = "Updated album song"
        try await publish(context)
        await presentation.load(albumID: album.localID, context: context)
        precondition(presentation.tracks.contains { $0.name == "Updated album song" })
        album.title = "Updated during cancelled reload"
        try await publish(context)
        let interruptedRefresh = Task { @MainActor in
            await presentation.load(albumID: album.localID, context: context)
        }
        await Task.yield()
        interruptedRefresh.cancel()
        await interruptedRefresh.value
        await presentation.load(albumID: album.localID, context: context)
        precondition(presentation.album?.name == "Updated during cancelled reload",
                     "Cancelled detail refresh must not mark the old presentation current")
        precondition(presentation.fullAlbums.allSatisfy { $0.title == "Updated during cancelled reload" },
                     "Full-album links must refresh with the displayed album metadata")
        track.album = nil
        try await publish(context)
        await presentation.load(albumID: album.localID, context: context)
        precondition(presentation.tracks.count == 99)
        let stableAlbum = presentation.album
        var detailRaceStarted = false
        let pendingArtist = Task { @MainActor in
            detailRaceStarted = true
            await presentation.load(artistID: artistRecord.localID, includesAlbums: true, context: context)
        }
        while !detailRaceStarted { await Task.yield() }
        await presentation.load(albumID: album.localID, context: context)
        await pendingArtist.value
        precondition(presentation.album === stableAlbum, "A warm album request revokes a pending artist generation")
        let previous = presentation.album
        let cancelled = Task { @MainActor in await presentation.load(artistID: artistRecord.localID, includesAlbums: true, context: context) }
        cancelled.cancel()
        await cancelled.value
        precondition(presentation.album === previous, "Cancelled work must not replace the visible detail")
        print("PASS: local artist/album reusable projections, graph deduplication, complete loading, ordering, metadata/membership publication, cancellation and warm-generation rejection")
    }

}

actor DerivedGate {
    private var continuation: CheckedContinuation<CatalogTrackDerivedValue, Never>?
    var waiting: Bool { continuation != nil }
    func wait() async -> CatalogTrackDerivedValue {
        await withCheckedContinuation { continuation = $0 }
    }
    func finish(_ value: CatalogTrackDerivedValue) {
        continuation?.resume(returning: value); continuation = nil
    }
}

extension PlaylistPresentationProbe {
    @MainActor static func checkDerivedState(context: ModelContext, playlist: Playlist, presentation: PlaylistTrackPresentation) async throws {
        let artist = LocalArtistRecord(matchKey: "derived-artist")
        artist.name = "Shared Artist"
        artist.providerReferencesData = try JSONEncoder().encode([CatalogEntityID(source: .qq, kind: .artist, providerID: "shared")])
        context.insert(artist)
        let first = LocalTrackRecord(matchKey: "derived-one"), second = LocalTrackRecord(matchKey: "derived-two")
        first.title = "One"; second.title = "Two"
        first.artists = [artist]; second.artists = [artist]
        context.insert(first); context.insert(second)
        let small = Playlist(source: .mock, providerID: "derived", name: "Derived")
        context.insert(small)
        for (index, record) in [first, first, second].enumerated() {
            let entry = PlaylistEntry(position: index, playlist: small); entry.record = record; context.insert(entry)
        }
        try await publish(context)
        await presentation.load(playlistID: small.localID, context: context)
        precondition(presentation.tracks.count == 3 && presentation.relatedArtists.count == 1)
        precondition(presentation.relatedArtists[0].appearanceCount == 2, "Related counts deduplicate repeated playlist entries by recording identity")
        let initialBuilds = presentation.buildCount
        let favoriteKey = presentation.orderKey(query: "", favoritesOnly: true, field: .playlistOrder, descending: false)
        await presentation.order(favoriteKey)
        precondition(presentation.visibleTracks.isEmpty)
        let favorites = Playlist(source: .mock, providerID: "derived-favorites", name: "Favorites", kind: .favorites)
        context.insert(favorites)
        let member = PlaylistEntry(position: 0, playlist: favorites); member.record = first; context.insert(member)
        try await publish(context)
        await presentation.load(playlistID: small.localID, context: context)
        await presentation.order(presentation.orderKey(query: "", favoritesOnly: true, field: .playlistOrder, descending: false))
        precondition(presentation.visibleTracks.count == 2 && presentation.visibleTracks.allSatisfy { $0.displayValue?.localID == first.localID && $0.modelContext == nil })
        await presentation.load(playlistID: small.localID, context: context)
        precondition(presentation.buildCount == initialBuilds + 1, "A newly published favorite revision invalidates the DTO projection once")
        member.playlist = nil
        try await publish(context)
        await presentation.load(playlistID: small.localID, context: context)
        await presentation.order(presentation.orderKey(query: "", favoritesOnly: true, field: .playlistOrder, descending: false))
        precondition(presentation.visibleTracks.isEmpty, "Published favorite removal invalidates cached filtering")
        let descending = presentation.orderKey(query: "", favoritesOnly: false, field: .playlistOrder, descending: true)
        await presentation.order(descending)
        precondition(presentation.visibleRows.map(\.id) == presentation.rows.reversed().map(\.id))
        let unchangedOrders = presentation.orderBuildCount
        for _ in 0..<100 { await presentation.order(descending) }
        precondition(presentation.orderBuildCount == unchangedOrders)
        artist.name = "Renamed Shared Artist"
        try await publish(context)
        await presentation.load(playlistID: small.localID, context: context)
        precondition(presentation.relatedArtists.first?.name == "Renamed Shared Artist")
        let oldOrder = presentation.orderKey(query: "One", favoritesOnly: false, field: .title, descending: false)
        await presentation.load(playlistID: playlist.localID, context: context)
        await presentation.order(oldOrder)
        precondition(presentation.loadedPlaylistID == playlist.localID && presentation.tracks.count == 999,
                     "A previous playlist's order request cannot publish on a new snapshot")
        await presentation.load(playlistID: small.localID, context: context)
        var warmRaceStarted = false
        let pendingPlaylist = Task { @MainActor in
            warmRaceStarted = true
            await presentation.load(playlistID: playlist.localID, context: context)
        }
        while !warmRaceStarted { await Task.yield() }
        await presentation.load(playlistID: small.localID, context: context)
        await pendingPlaylist.value
        precondition(presentation.loadedPlaylistID == small.localID && presentation.tracks.count == 3,
                     "A warm playlist request revokes an in-flight different playlist")
        let otherContainer = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let otherContext = ModelContext(otherContainer)
        let other = Playlist(localID: playlist.localID, source: .mock, providerID: "same-id", name: "Other context")
        otherContext.insert(other)
        try await publish(otherContext)
        precondition(presentation.sourceKey(playlistID: playlist.localID, context: context).context != presentation.sourceKey(playlistID: other.localID, context: otherContext).context)
        precondition(!presentation.isCurrentSource(playlistID: other.localID, context: otherContext))
        await presentation.load(playlistID: other.localID, context: otherContext)
        precondition(presentation.loadedPlaylistID == playlist.localID && presentation.tracks.isEmpty,
                     "The same UUID in another context must not reuse previous SwiftData projections")

        let local = LocalTrackDerivedPresentation()
        await presentation.load(playlistID: small.localID, context: context)
        let snapshot = presentation.snapshotID
        await local.load(presentation.tracks, snapshotID: snapshot, context: context, includesSeeds: true)
        precondition(local.artists.first?.appearanceCount == 2 && local.seeds.count == 3)
        let localBuilds = local.buildCount
        for _ in 0..<100 { await local.load(presentation.tracks, snapshotID: snapshot, context: context, includesSeeds: true) }
        precondition(local.buildCount == localBuilds)
        artist.providerReferencesData = try JSONEncoder().encode([CatalogEntityID(source: .qq, kind: .artist, providerID: "changed")])
        try await publish(context)
        await local.load(presentation.tracks, snapshotID: snapshot, context: context, includesSeeds: true)
        precondition(local.seeds[0].artistSnapshots[0].alternateIDs?.first?.providerID == "changed",
                     "New read revision invalidates derived aliases while the display snapshot ID stays constant")

        let seedAlbum = LocalAlbumRecord(matchKey: "dto-seed-album")
        seedAlbum.title = "Provider album"; seedAlbum.artist = artist
        let albumIDs = [CatalogEntityID(source: .qq, kind: .album, providerID: "seed-album-qq"),
                        CatalogEntityID(source: .netease, kind: .album, providerID: "seed-album-ne")]
        seedAlbum.providerReferencesData = try JSONEncoder().encode(albumIDs)
        context.insert(seedAlbum)
        let selectedEndpoint = CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: "seed-qq"),
            playbackID: "seed-qq", providerType: nil, lyricID: nil, duration: 180)
        let alternateEndpoint = CatalogTrackReference(id: .init(source: .netease, kind: .track, providerID: "seed-ne"),
            playbackID: "seed-ne", providerType: nil, lyricID: nil, duration: 180)
        first.providerReferencesData = try JSONEncoder().encode([selectedEndpoint, alternateEndpoint])
        first.album = seedAlbum; first.albumName = seedAlbum.title
        for entry in small.entries where entry.record === first {
            entry.providerReferenceData = try JSONEncoder().encode(selectedEndpoint)
        }
        try await publish(context)
        await presentation.load(playlistID: small.localID, context: context)
        let display = presentation.rows[0].track
        let seed = LocalRelatedTrackSeed(display, artistIDs: [])
        let providerSeed = seed.resolve(artists: seed.value.artistSnapshots)
        precondition(providerSeed.source == .qq && providerSeed.playbackID == "seed-qq",
                     "Collaboration seed preserves the entry-selected endpoint")
        precondition(providerSeed.albumSnapshot?.providerID == "seed-album-qq"
                     && Set(providerSeed.albumSnapshot?.alternateIDs ?? []) == Set(albumIDs),
                     "DTO collaboration seed preserves the album provider route and alternate identities")
        precondition(Set(providerSeed.alternateProviders?.map(\.searchID) ?? []) == Set([selectedEndpoint.searchID, alternateEndpoint.searchID]),
                     "DTO collaboration seed retains all recording endpoints")
        print("PASS: DTO collaboration seed preserves selected endpoint, album provider route and alternate identities")

        let catalog = CatalogTrackDerivedPresentation()
        let gate = DerivedGate(), oldRevision = UUID(), newRevision = UUID()
        let old = Task { await catalog.load([], revision: oldRevision, derive: { _ in await gate.wait() }) }
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await gate.waiting) { precondition(ContinuousClock.now < deadline); await Task.yield() }
        await catalog.load([], revision: newRevision, derive: { values in
            precondition(!Thread.isMainThread, "The actual catalog owner executes its pure work off the main thread")
            return try CatalogTrackDerivedValue.make(values)
        })
        await gate.finish(.init(artists: [], totalDuration: 999))
        await old.value
        precondition(catalog.loadedRevision == newRevision && catalog.totalDuration == 0)
        let reuseGate = DerivedGate()
        let pending = Task { await catalog.load([], revision: UUID(), derive: { _ in await reuseGate.wait() }) }
        while !(await reuseGate.waiting) { await Task.yield() }
        await catalog.load([], revision: newRevision)
        await reuseGate.finish(.init(artists: [], totalDuration: 123))
        await pending.value
        precondition(catalog.loadedRevision == newRevision && catalog.totalDuration == 0,
                     "A→B pending→A reuse revokes B's commit even without task cancellation")
        let cancelled = Task { await catalog.load([], revision: UUID()) }
        cancelled.cancel(); await cancelled.value
        precondition(catalog.loadedRevision == newRevision)
        print("PASS: cached related recording counts, lightweight source/order keys, published favorite invalidation, stable warm arrays, context isolation, stale order rejection, artist alias refresh and gated off-main catalog latest-result/cancellation")
    }
}
