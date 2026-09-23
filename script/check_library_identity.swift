import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}

@main
struct LibraryIdentityProbe {
    @MainActor static func main() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        try checkCache()
        try checkArtistPresentation()
        let savedID = try seedAndCheck(url: url)
        let container = try ModelContainer(for: Schema(ElkSchema.models), configurations: [ModelConfiguration(url: url)])
        let context = ModelContext(container)
        let tracks = try context.fetch(FetchDescriptor<Track>())
        let matching = tracks.filter { $0.name == "Song" && $0.albumName == "Album" && $0.duration < 202 }
        precondition(matching.count == 2 && matching.allSatisfy { $0.identityRecord?.localID == savedID })
        precondition(matching.first!.libraryPlayCount == 7, "Counts must survive reload")
        precondition(matching.first!.artists.first!.identityRecord?.artworkURL == "https://example.com/artist.jpg", "Shared artwork must survive reload")
        precondition(matching.first!.artists.first!.identityRecord?.artworkSourceRaw == CatalogSource.netease.rawValue)
        precondition(matching.first!.album!.identityRecord!.isFavorite, "Album favorite must persist")
        precondition(!matching.first!.artists.first!.identityRecord!.isFavorite, "Artist favorite remains independent")
        precondition(matching.allSatisfy(\.isFavorite), "Song favorite is shared across sources")
        let fallbackRecords = try context.fetch(FetchDescriptor<LocalAlbumRecord>()).filter { $0.matchKey.hasPrefix("library-group:") }
        precondition(fallbackRecords.count == 1 && fallbackRecords[0].isFavorite, "Display-only album favorite must persist")
        print("PASS: independent favorites, playlist-only membership, cross-source identities, distinct versions, ambiguous names, removal, counts, persisted IDs and source album routes")
    }

    @MainActor static func checkArtistPresentation() throws {
        let container = try ModelContainer(for: Schema(ElkSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        let artist = Artist(source: .netease, providerID: "jay", name: "周杰倫", isInLibrary: false)
        let track = Track(source: .netease, providerID: "nocturne", playbackID: "nocturne", name: "夜曲",
                          artistNames: ["周杰倫"], albumName: "十一月的蕭邦", duration: 226, artists: [artist])
        let playlist = Playlist(source: .mock, providerID: "artist-presentation", name: "Saved")
        context.insert(PlaylistEntry(position: 0, playlist: playlist, track: track))
        try LocalLibraryIdentityStore.reconcile(in: context)
        let cache = PlaylistLibraryCache()
        let entries = try context.fetch(FetchDescriptor<PlaylistEntry>())
        let snapshot = cache.snapshot(entries: entries, context: context)
        let group = snapshot.artists.first!
        precondition(group.name == "周杰伦")
        precondition(snapshot.albums.first?.artistName == "周杰伦")
        precondition(artist.name == "周杰倫", "Display conversion must preserve provider metadata")
        precondition(MusicDisplayText.simplified("張學友 / BIGBANG") == "张学友 / BIGBANG")
        for query in ["周杰伦", "周杰倫"] {
            precondition(MusicDisplayText.matches(group.name, query: query))
            precondition(libraryTrackMatches(track, query: query))
        }
        let record = artist.identityRecord!
        precondition(group.record === record && !record.isFavorite)
        record.isFavorite = true
        try context.save()
        precondition(cache.snapshot(entries: entries, context: context).artists.first?.record?.isFavorite == true,
                     "Cached artist rows must reflect favorite changes")
        record.isFavorite = false
        precondition(group.record?.isFavorite == false)
        print("PASS: simplified artist presentation, original metadata, traditional/simplified search and live artist favorites")
    }

    @MainActor static func checkCache() throws {
        let container = try ModelContainer(for: Schema(ElkSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        let playlist = Playlist(source: .mock, providerID: "cache-test", name: "Cache test")
        context.insert(playlist)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<500 {
            let track = Track(source: .mock, providerID: "cache-\(index)", playbackID: "cache-\(index)",
                              name: "Song \(500 - index)", artistNames: ["Artist"], albumName: "Album", duration: 200)
            context.insert(PlaylistEntry(position: index, addedAt: date.addingTimeInterval(Double(index)), playlist: playlist, track: track))
        }
        try context.save()
        var entries = try context.fetch(FetchDescriptor<PlaylistEntry>())
        let cache = PlaylistLibraryCache()
        let first = cache.snapshot(entries: entries, context: context)
        precondition(first.tracks.first?.name == "Song 1", "Natural title order must be preserved")
        precondition(first.recentlyAddedTracks.first?.name == "Song 1")
        let start = Date.now
        for _ in 0..<30 {
            _ = cache.snapshot(entries: entries.reversed(), context: context)
        }
        let cachedSeconds = Date.now.timeIntervalSince(start)
        precondition(cache.buildCount == 1, "Page switches and query reordering must reuse the snapshot")
        let uncachedStart = Date.now
        for _ in 0..<30 { _ = PlaylistLibrarySnapshot(entries: entries) }
        let uncachedSeconds = Date.now.timeIntervalSince(uncachedStart)
        print("BENCH: 500 tracks, 30 reads: cached=\(cachedSeconds)s, rebuilt=\(uncachedSeconds)s")

        let changed = entries[0]
        changed.track!.name = "AAA"
        precondition(cache.snapshot(entries: entries, context: context).tracks.first === changed.track,
                     "A property edit must invalidate before the next run-loop turn")
        changed.addedAt = date.addingTimeInterval(10_000)
        precondition(cache.snapshot(entries: entries, context: context).recentlyAddedTracks.first === changed.track)
        let beforeInsert = cache.buildCount
        let added = Track(source: .mock, providerID: "extra", playbackID: "extra", name: "New song", duration: 200)
        let newEntry = PlaylistEntry(position: 500, playlist: playlist, track: added)
        context.insert(newEntry)
        entries.append(newEntry)
        precondition(cache.snapshot(entries: entries, context: context).tracks.count == 501)
        precondition(cache.buildCount == beforeInsert + 1)
        context.delete(newEntry)
        entries.removeLast()
        precondition(cache.snapshot(entries: entries, context: context).tracks.count == 500)
        playlist.kind = .recentlyPlayed
        precondition(cache.snapshot(entries: entries, context: context).tracks.isEmpty,
                     "Recently played is excluded even when entry IDs are unchanged")
        playlist.kind = .playlist
        precondition(cache.snapshot(entries: entries, context: context).tracks.count == 500)
        print("PASS: shared cache reuse, natural ordering, immediate rename/date invalidation, insertion, deletion and playlist membership changes")
    }

    @MainActor static func seedAndCheck(url: URL) throws -> UUID {
        let container = try ModelContainer(for: Schema(ElkSchema.models), configurations: [ModelConfiguration(url: url)])
        let context = ModelContext(container)
        func make(_ source: CatalogSource, _ id: String, name: String = "Song", duration: Double = 200) -> Track {
            let artist = Artist(source: source, providerID: "artist-\(id)", name: "Artist", isInLibrary: false)
            let album = Album(source: source, providerID: "album-\(id)", name: "Album", isInLibrary: false, artist: artist)
            let track = Track(source: source, providerID: id, playbackID: id, name: name, artistNames: ["Artist"],
                              albumID: album.providerID, albumName: "Album", duration: duration,
                              isInLibrary: false, album: album, artists: [artist])
            context.insert(track)
            return track
        }
        let displayTrack = Track(source: .netease, providerID: "display-song", playbackID: "display-song", name: "Display song", albumName: "No provider album ID", duration: 200)
        context.insert(displayTrack)
        let displayGroup = LibraryAlbumGroup(id: LibraryAlbumGroup.key(displayTrack), tracks: [displayTrack])
        let displayRecord = try LocalLibraryIdentityStore.albumRecord(for: displayGroup, in: context)
        displayRecord.isFavorite = true
        let sameRecord = try LocalLibraryIdentityStore.albumRecord(for: displayGroup, in: context)
        precondition(sameRecord === displayRecord && sameRecord.isFavorite)
        precondition(displayTrack.album == nil && displayGroup.fullAlbums.isEmpty, "A display-only favorite must not invent a provider route")
        let a = make(.netease, "a")
        a.artists.first!.pictureID = "https://example.com/artist.jpg"
        a.album?.pictureID = "https://example.com/album.jpg"
        let b = make(.qq, "b", duration: 201)
        let live = make(.qq, "live", name: "Song (Live)")
        let long = make(.joox, "long", duration: 280)
        let cached = make(.netease, "cached", name: "Only previewed")
        let playlist = Playlist(source: .mock, providerID: "saved", name: "Saved")
        let favorites = Playlist(source: .mock, providerID: "favorites", name: "Favorites", kind: .favorites)
        let recent = Playlist(source: .mock, providerID: "recent", name: "Recent", kind: .recentlyPlayed)
        for (index, track) in [a, b, live, long].enumerated() {
            context.insert(PlaylistEntry(position: index, playlist: playlist, track: track))
        }
        context.insert(PlaylistEntry(position: 0, playlist: favorites, track: a))
        context.insert(PlaylistEntry(position: 0, playlist: recent, track: cached))
        try context.save()
        try LocalLibraryIdentityStore.reconcile(in: context)
        precondition(a.identityRecord === b.identityRecord)
        precondition(a.album?.identityRecord === b.album?.identityRecord)
        precondition(a.artists.first?.identityRecord === b.artists.first?.identityRecord)
        precondition(b.artists.first?.artworkURL == "https://example.com/artist.jpg")
        precondition(b.album?.identityRecord?.artworkURL == "https://example.com/album.jpg")
        precondition(a.identityRecord !== live.identityRecord && a.identityRecord !== long.identityRecord)
        a.album!.identityRecord!.isFavorite = true
        precondition(b.album!.identityRecord!.isFavorite)
        precondition(!b.artists.first!.identityRecord!.isFavorite)
        precondition(b.isFavorite)
        a.playCount = 3; b.playCount = 4
        try LocalEntityStore.migrate(in: context)
        var entries = try context.fetch(FetchDescriptor<PlaylistEntry>())
        var library = PlaylistLibrarySnapshot(entries: entries)
        precondition(library.tracks.count == 3 && !library.tracks.contains { $0 === cached })
        precondition(library.tracks.first { $0.identityRecord === a.identityRecord }?.source == .qq,
                     "Saved QQ variant takes priority over an earlier saved NetEase variant")
        precondition(a.libraryPlayCount == 7)
        let album = library.albums.first { $0.tracks.contains { $0.identityRecord === a.identityRecord } }!
        precondition(album.fullAlbums.map(\.source) == [.qq, .netease])
        precondition(Set(album.fullAlbums.map(\.providerID)) == ["album-a", "album-b"])
        let savedID = a.identityRecord!.localID
        try LocalLibraryIdentityStore.reconcile(in: context)
        precondition(a.identityRecord!.localID == savedID)
        // Removing one source and one playlist must not remove the remaining favorite.
        for entry in entries where entry.playlist === playlist { context.delete(entry) }
        try context.save()
        entries = try context.fetch(FetchDescriptor<PlaylistEntry>())
        library = PlaylistLibrarySnapshot(entries: entries)
        precondition(library.tracks.count == 1 && library.tracks[0].identityRecord!.localID == savedID)
        precondition(library.tracks[0].identityRecord === a.identityRecord, "Membership belongs to the entity independently of the selected provider")
        return savedID
    }
}
