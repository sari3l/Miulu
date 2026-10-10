import Foundation
import Observation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

@main struct LibraryHomeProbe {
    @MainActor static func main() async throws {
        let fixture = try BrowseDTOFixture()
        defer { fixture.cleanup() }
        let context = fixture.context
        context.autosaveEnabled = false
        let playlist = Playlist(source: .mock, providerID: "fixture", name: "Fixture")
        let favorites = Playlist(source: .mock, providerID: "favorites", name: "Favorites", kind: .favorites)
        let recent = Playlist(source: .mock, providerID: "recent", name: "Recent", kind: .recentlyPlayed)
        for value in [playlist, favorites, recent] { context.insert(value) }
        let baseDate = Date(timeIntervalSince1970: 1_000_000)
        var records: [LocalTrackRecord] = []
        var albumRecords: [LocalAlbumRecord] = []
        for index in 0..<20 {
            let artist = LocalArtistRecord(matchKey: "artist-\(index)")
            artist.name = "Artist \(index)"
            let album = LocalAlbumRecord(matchKey: "album-\(index)")
            album.title = String(format: "Album %02d", index)
            album.artist = artist
            album.artworkURL = "https://fixture.invalid/\(index).jpg"
            context.insert(album)
            albumRecords.append(album)
        }
        for index in 0..<1000 {
            let record = LocalTrackRecord(matchKey: "song-\(index)")
            record.title = "Song \(index)"
            record.album = albumRecords[index / 50]
            record.albumName = record.album!.title
            record.artists = [record.album!.artist!]
            record.artistNames = [record.artists[0].name]
            record.trackNumber = 50 - index % 50
            let reference = CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: "\(index)"),
                                                  playbackID: "\(index)", providerType: nil, lyricID: nil, duration: 180)
            record.providerReferencesData = try JSONEncoder().encode([reference])
            context.insert(record)
            records.append(record)
            add(record, to: playlist, at: index, date: baseDate.addingTimeInterval(-Double(index)), context: context)
            if index % 5 == 0 { add(record, to: favorites, at: index / 5, date: baseDate.addingTimeInterval(-Double(index)), context: context) }
            if index < 200 { add(record, to: recent, at: index, date: baseDate.addingTimeInterval(Double(index) + 1000), context: context) }
        }
        try await fixture.publish()
        let presentation = LibraryHomePresentation()

        let old = LegacyBrowseSnapshotOracle(entries: try context.fetch(FetchDescriptor<PlaylistEntry>()))
        await presentation.load(in: context)
        precondition(presentation.albums.map(\.id) == old.recentlyAddedAlbums.prefix(8).map(\.id))
        precondition(presentation.albums.map(\.title) == old.recentlyAddedAlbums.prefix(8).map(\.title))
        precondition(presentation.albums.map(\.artistName) == old.recentlyAddedAlbums.prefix(8).map(\.artistName))
        precondition(presentation.albums.map(\.artworkURL) == old.recentlyAddedAlbums.prefix(8).map(\.artworkURL))
        for _ in 0..<100 { await presentation.load(in: context) }
        precondition(presentation.buildCount == 1)
        await presentation.load(in: context, query: "Album 19")
        precondition(presentation.albums.map(\.id) == [albumRecords[19].localID.uuidString], "Search must include albums beyond the first eight")
        precondition(presentation.buildCount == 1, "Search reuses scalar labels")

        let unchanged = presentation.request(query: "Album 19", context: context)
        albumRecords[19].title = "Renamed"
        await presentation.load(in: context, query: "Album 19")
        precondition(presentation.albums.map(\.title) == ["Album 19"], "Unpublished model edits cannot change DTOs")
        precondition(presentation.request(query: "Album 19", context: context) == unchanged)
        try await fixture.publish()
        precondition(presentation.request(query: "Album 19", context: context) != unchanged)
        await presentation.load(in: context, query: "Renamed")
        precondition(presentation.albums.map(\.title) == ["Renamed"], "Published metadata changes refresh the visible title")
        let builds = presentation.buildCount
        recent.entries[0].lastPlayedAt = Date()
        add(records[201], to: recent, at: 201, date: Date(), context: context)
        try await fixture.publish()
        await presentation.load(in: context, query: "Renamed")
        precondition(presentation.buildCount == builds && presentation.albums.map(\.title) == ["Renamed"], "A new DTO revision preserves recent-play exclusion")

        // A new membership entry changes the newest album even at equal total count.
        let previousEntry = playlist.entries.first { $0.record === records[999] }!
        context.delete(previousEntry)
        add(records[999], to: playlist, at: 999, date: Date(), context: context)
        try await fixture.publish()
        await presentation.load(in: context)
        precondition(presentation.albums.first?.id == albumRecords[19].localID.uuidString)
        // Staging rows and unrelated metadata saves cannot churn the home cache.
        let stableBuilds = presentation.buildCount
        let staged = PlaylistEntry(position: 0)
        staged.record = records[999]
        context.insert(staged)
        records[999].playCount += 1
        try await fixture.publish()
        await presentation.load(in: context)
        precondition(presentation.buildCount == stableBuilds && presentation.albums.first?.id == albumRecords[19].localID.uuidString, "Staging entries never become library membership")

        // Publication, rather than model-context notifications, changes the request key
        // even when no view is alive and another tab changes membership.
        let newAlbum = LocalAlbumRecord(matchKey: "new-album")
        newAlbum.title = "Favorite only album"
        let newRecord = LocalTrackRecord(matchKey: "new-record")
        newRecord.title = "New favorite"
        newRecord.album = newAlbum
        context.insert(newRecord)
        let newEntry = add(newRecord, to: favorites, at: 201, date: Date().addingTimeInterval(1), context: context)
        try await fixture.publish()
        await presentation.load(in: context)
        precondition(presentation.albums.first?.title == "Favorite only album")
        context.delete(newEntry)
        try await fixture.publish()
        await presentation.load(in: context)
        precondition(!presentation.albums.contains { $0.id == newAlbum.localID.uuidString }, "Removing the final membership removes the album even if its metadata remains")

        albumRecords[19].title = "Cancel and retry"
        try await fixture.publish()
        let interrupted = Task { @MainActor in await presentation.load(in: context, query: "Cancel") }
        await Task.yield()
        interrupted.cancel()
        await interrupted.value
        await presentation.load(in: context, query: "Cancel")
        precondition(presentation.albums.map(\.title) == ["Cancel and retry"])
        // Cancelling a query leaves the original query cache retryable too.
        let cancelledSearch = Task { @MainActor in await presentation.load(in: context, query: "Album 10") }
        cancelledSearch.cancel()
        await cancelledSearch.value
        await presentation.load(in: context, query: "Album 10")
        precondition(presentation.albums.map(\.title) == ["Album 10"])

        // Returning to the last applied query must revoke an in-flight query,
        // even though the requested result itself can take the warm path.
        await presentation.load(in: context, query: "Album 10")
        let oldQueryLoad = Task { @MainActor in await presentation.load(in: context, query: "Album 11") }
        await Task.yield()
        await presentation.load(in: context, query: "Album 10")
        await oldQueryLoad.value
        precondition(presentation.albums.map(\.title) == ["Album 10"], "A warm query must supersede older in-flight work")

        let oldSourceKey = presentation.request(query: "Album 10", context: context)
        let oldSourceLoad = Task { @MainActor in await presentation.load(in: context, query: "Album") }
        await Task.yield()
        albumRecords[10].title = "Published source change"
        try await fixture.publish()
        precondition(presentation.request(query: "Album 10", context: context) != oldSourceKey)
        await presentation.load(in: context, query: "Published source change")
        await oldSourceLoad.value
        precondition(presentation.albums.map(\.title) == ["Published source change"], "A late source revision cannot restore obsolete labels")

        let otherFixture = try BrowseDTOFixture()
        defer { otherFixture.cleanup() }
        let otherContext = otherFixture.context
        try await otherFixture.publish()
        await presentation.load(in: otherContext)
        precondition(presentation.albums.isEmpty, "A new context cannot reuse another library")
        let otherBuilds = presentation.buildCount
        albumRecords[0].title = "Changed in detached context"
        try await fixture.publish()
        await presentation.load(in: otherContext)
        precondition(presentation.albums.isEmpty && presentation.buildCount == otherBuilds)
        await presentation.load(in: context)
        precondition(presentation.albums.count == 8)
        let overlapping = LibraryHomePresentation()
        let oldContextLoad = Task { @MainActor in await overlapping.load(in: context) }
        await Task.yield()
        await overlapping.load(in: otherContext)
        await oldContextLoad.value
        precondition(overlapping.albums.isEmpty, "A late old-context load cannot overwrite the newer context")
        let publishedBuilds = presentation.buildCount
        try await fixture.publish()
        await presentation.load(in: context)
        precondition(presentation.buildCount == publishedBuilds, "Equivalent source publication reuses unchanged labels")
        let legacyCount = try context.fetchCount(FetchDescriptor<Track>())
        precondition(legacyCount == 0, "Home never persists disposable projections")
        print("PASS: home scalar cache, 1000 tracks/20 albums, legacy snapshot equivalence, eight-row limit, full search, metadata/membership refresh, recent/stage exclusion, cancellation retry and context isolation")
        try await legacyAndDuplicateCases()
    }

    @MainActor @discardableResult static func add(_ record: LocalTrackRecord, to playlist: Playlist, at position: Int,
                                                   date: Date, context: ModelContext) -> PlaylistEntry {
        let entry = PlaylistEntry(position: position, addedAt: date, playlist: playlist)
        entry.record = record
        context.insert(entry)
        return entry
    }

    @MainActor static func legacyAndDuplicateCases() async throws {
        let fixture = try BrowseDTOFixture()
        defer { fixture.cleanup() }
        let context = fixture.context
        context.autosaveEnabled = false
        let playlist = Playlist(source: .mock, providerID: "mixed", name: "Mixed")
        context.insert(playlist)
        for index in 0..<12 {
            let track = Track(source: index.isMultiple(of: 2) ? .qq : .netease,
                              providerID: "\(index)", playbackID: "\(index)", name: "Legacy \(index)",
                              artistNames: ["Legacy artist"], albumID: index < 3 ? "provider-album" : nil,
                              albumName: index < 3 ? "Provider album" : "Text album \(index)", duration: 180)
            let entry = PlaylistEntry(position: index, addedAt: Date(timeIntervalSince1970: Double(index)), playlist: playlist, track: track)
            context.insert(entry)
        }
        let record = LocalTrackRecord(matchKey: "canonical-without-album")
        record.title = "Canonical"
        record.albumName = "Name only album"
        record.artistNames = ["Fallback artist"]
        context.insert(record)
        for (index, source) in [CatalogSource.netease, .qq].enumerated() {
            let reference = CatalogTrackReference(id: .init(source: source, kind: .track, providerID: "canonical"),
                                                  playbackID: "canonical", providerType: nil, lyricID: nil, duration: 180)
            let entry = add(record, to: playlist, at: 20 + index, date: Date(timeIntervalSince1970: Double(20 + index)), context: context)
            entry.providerReferenceData = try JSONEncoder().encode(reference)
        }
        // The read graph accepts canonical records after the actual startup
        // migration, never pre-migration provider cache rows.
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            try LocalLibraryIdentityStore.reconcile(in: context)
            try LocalEntityStore.migrate(in: context)
        }
        try await fixture.publish()
        let old = LegacyBrowseSnapshotOracle(entries: try context.fetch(FetchDescriptor<PlaylistEntry>()))
        let presentation = LibraryHomePresentation()
        await presentation.load(in: context)
        precondition(presentation.albums.map(\.id) == old.recentlyAddedAlbums.prefix(8).map(\.id))
        precondition(presentation.albums.map(\.title) == old.recentlyAddedAlbums.prefix(8).map(\.title))
        precondition(presentation.albums.map(\.artistName) == old.recentlyAddedAlbums.prefix(8).map(\.artistName))
        print("PASS: legacy tracks, provider album IDs, name-only albums and duplicate canonical endpoint priority match previous grouping")
    }
}
