import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}

@main
struct LibraryIdentityProbe {
    @MainActor static func main() async throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        try await checkCanonicalMetadataIdentity(url: url.deletingLastPathComponent())
        try await checkCache()
        try await checkRecentPlaybackCache()
        try await checkArtistPresentation()
        let savedID = try await seedAndCheck(url: url)
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(url: url)])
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

    @MainActor static func checkCanonicalMetadataIdentity(url: URL) async throws {
        func value(_ source: CatalogSource, _ id: String, title: String) -> MusicTrackSnapshot {
            MusicTrackSnapshot(source: source, catalogID: id, playbackID: id, title: title,
                               artists: ["Canonical Artist"], album: "Canonical Album",
                               pictureID: nil, lyricID: nil, duration: 200)
        }
        // Exercise both the single-action lookup and the held batch index, and
        // an already-drifted store written by an earlier version of the app.
        for indexed in [false, true] {
            for legacyDrift in [false, true] {
                let location = url.appendingPathComponent("canonical-\(indexed)-\(legacyDrift).store")
                let container = try ModelContainer(for: Schema(MiuluSchema.models),
                    configurations: [ModelConfiguration(url: location, cloudKitDatabase: .none)])
                let context = ModelContext(container)
                let qq = value(.qq, "preferred", title: "Canonical Song")
                let netease = value(.netease, "linked", title: "Lower Priority Rename")
                var linked = qq
                linked.alternateProviders = netease.providerReferences
                let saved = try LocalEntityStore.track(linked, in: context)
                let id = saved.localID
                saved.playCount = 7
                let favorites = Playlist(source: .mock, providerID: "favorites", name: "Favorites", kind: .favorites)
                let entry = PlaylistEntry(position: 0, playlist: favorites)
                entry.record = saved
                context.insert(entry)
                try context.save()
                let heldIndex = indexed ? try await LocalEntityStore.importIndex(in: context) : nil
                let updated = try LocalEntityStore.track(netease, in: context)
                precondition(updated === saved && saved.title == qq.title,
                             "Lower-priority provider must preserve canonical metadata and identity")
                if legacyDrift {
                    saved.matchKey = "recording:" + UnifiedCatalogIdentity.recordingKey(title: netease.title, artists: netease.artists)!
                }
                try context.save()
                // Reopen when simulating a previous release: no live import
                // index or in-process fix may hide the persisted inconsistency.
                let reopened = legacyDrift ? try ModelContainer(for: Schema(MiuluSchema.models),
                    configurations: [ModelConfiguration(url: location, cloudKitDatabase: .none)]) : container
                let testContext = legacyDrift ? ModelContext(reopened) : context
                let legacyIndex = legacyDrift && indexed ? try await LocalEntityStore.importIndex(in: testContext) : nil
                let joox = value(.joox, "new-provider", title: qq.title)
                let merged = try LocalEntityStore.track(joox, in: testContext)
                precondition(merged.localID == id,
                             "Metadata-priority drift split the same recording (indexed=\(indexed), legacy=\(legacyDrift))")
                precondition(merged.playCount == 7)
                precondition(merged.matchKey == "recording:" + UnifiedCatalogIdentity.recordingKey(title: qq.title, artists: qq.artists)!)
                try testContext.save()
                let persistedContainer = try ModelContainer(for: Schema(MiuluSchema.models),
                    configurations: [ModelConfiguration(url: location, cloudKitDatabase: .none)])
                let reader = ModelContext(persistedContainer)
                let persisted = try reader.fetch(FetchDescriptor<LocalTrackRecord>())
                precondition(persisted.count == 1 && persisted[0].localID == id && persisted[0].playCount == 7)
                let membership = try reader.fetch(FetchDescriptor<PlaylistEntry>())
                precondition(membership.count == 1 && membership[0].record?.localID == id && membership[0].playlist?.kind == .favorites)
                precondition(Set(persisted[0].providerReferences.map(\.id.source)) == [.qq, .netease, .joox])
                withExtendedLifetime((heldIndex, legacyIndex)) {}
            }
        }
        print("PASS: canonical metadata identity across lower-priority rename, batch index, legacy drift, SQLite reload, favorites and play counts")
    }

    @MainActor static func view(_ context: ModelContext, _ cache: PlaylistLibraryCache) async throws -> PlaylistLibrarySnapshot {
        guard let result = await cache.snapshot(context: context) else { throw CancellationError() }
        return result
    }
    @MainActor static func publish(_ context: ModelContext) async throws {
        try context.save()
        try await LibraryReadStore.reload(in: context)
    }

    @MainActor static func checkRecentPlaybackCache() async throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        let record = LocalTrackRecord(matchKey: "history-cache")
        record.title = "Saved song"; record.artistNames = ["Artist"]
        record.providerReferencesData = try JSONEncoder().encode([CatalogTrackReference(
            id: .init(source: .qq, kind: .track, providerID: "saved"), playbackID: "saved", providerType: nil, lyricID: nil, duration: 200)])
        let saved = Playlist(source: .mock, providerID: "saved", name: "Saved")
        let history = Playlist(source: .mock, providerID: "history", name: "History", kind: .recentlyPlayed)
        context.insert(record)
        let membership = PlaylistEntry(position: 0, playlist: saved); membership.record = record; context.insert(membership)
        try await publish(context)
        let cache = PlaylistLibraryCache()
        let original = try await view(context, cache)
        let initialBuilds = cache.buildCount
        let played = PlaylistEntry(position: 0, playlist: history); played.record = record; context.insert(played)
        try await publish(context)
        _ = try await view(context, cache)
        record.playCount += 1; played.lastPlayedAt = .now
        try await publish(context)
        let recent = try await view(context, cache)
        precondition(cache.buildCount == initialBuilds, "Recent membership and counters must not rebuild the saved library")
        precondition(recent.tracks.first?.libraryPlayCount == 1, "Read values still expose the committed play count")
        precondition(original.tracks.first?.libraryPlayCount == 0, "Previously published values are immutable")
        record.title = "Renamed"
        try await publish(context)
        let renamed = try await view(context, cache)
        precondition(renamed.tracks.first?.name == "Renamed")
        precondition(cache.buildCount == initialBuilds + 1, "Stored metadata must still invalidate")
        context.delete(membership)
        try await publish(context)
        let removed = try await view(context, cache)
        precondition(removed.tracks.isEmpty, "Removing library membership must still invalidate")
        print("PASS: recent playback does not rebuild saved-library projections; counts, rename and removal still update")
    }

    @MainActor static func checkArtistPresentation() async throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        let artist = Artist(source: .netease, providerID: "jay", name: "周杰倫", isInLibrary: false)
        let track = Track(source: .netease, providerID: "nocturne", playbackID: "nocturne", name: "夜曲",
                          artistNames: ["周杰倫"], albumName: "十一月的蕭邦", duration: 226, artists: [artist])
        let playlist = Playlist(source: .mock, providerID: "artist-presentation", name: "Saved")
        context.insert(PlaylistEntry(position: 0, playlist: playlist, track: track))
        try LocalLibraryIdentityStore.reconcile(in: context)
        let cache = PlaylistLibraryCache()
        try await publish(context)
        let snapshot = try await view(context, cache)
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
        precondition(group.record?.localID == record.localID && !record.isFavorite)
        record.isFavorite = true
        try await publish(context)
        let favorited = try await view(context, cache)
        precondition(favorited.artists.first?.record?.isFavorite == true,
                     "Cached artist rows must reflect committed favorite changes")
        record.isFavorite = false
        try await publish(context)
        let unfavorited = try await view(context, cache)
        precondition(unfavorited.artists.first?.record?.isFavorite == false)
        precondition(group.record?.isFavorite == false && favorited.artists.first?.record?.isFavorite == true,
                     "Older DTO revisions cannot be mutated through a database reference")
        print("PASS: simplified artist presentation, original metadata, traditional/simplified search and live artist favorites")
    }

    @MainActor static func checkCache() async throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        let playlist = Playlist(source: .mock, providerID: "cache-test", name: "Cache test")
        context.insert(playlist)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var entries: [PlaylistEntry] = []
        for index in 0..<500 {
            let record = LocalTrackRecord(matchKey: "cache-\(index)")
            record.title = "Song \(500 - index)"; record.artistNames = ["Artist"]; record.albumName = "Album"; record.duration = 200
            record.providerReferencesData = try JSONEncoder().encode([CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: "cache-\(index)"), playbackID: "cache-\(index)", providerType: nil, lyricID: nil, duration: 200)])
            let entry = PlaylistEntry(position: index, addedAt: date.addingTimeInterval(Double(index)), playlist: playlist)
            entry.record = record; context.insert(entry); entries.append(entry)
        }
        try await publish(context)
        let cache = PlaylistLibraryCache()
        let first = try await view(context, cache)
        precondition(first.tracks.first?.name == "Song 1", "Natural title order must be preserved")
        precondition(first.recentlyAddedTracks.first?.name == "Song 1")
        precondition(first.tracks.allSatisfy { $0.modelContext == nil && $0.entityRecord == nil && $0.localRecord == nil && $0.displayValue != nil })
        let start = Date.now
        for _ in 0..<30 { _ = try await view(context, cache) }
        let cachedSeconds = Date.now.timeIntervalSince(start)
        precondition(cache.buildCount == 1, "Page switches must reuse the snapshot")
        print("BENCH: 500 tracks, 30 cached value reads: \(cachedSeconds)s")

        let changed = entries[0], changedID = entries[0].record!.localID
        changed.record!.title = "AAA"
        precondition(first.tracks.first?.name == "Song 1", "Pending database changes must not alter a published DTO")
        try await publish(context)
        let renamed = try await view(context, cache)
        precondition(renamed.tracks.first?.canonicalID == changedID && renamed.tracks.first?.name == "AAA")
        changed.addedAt = date.addingTimeInterval(10_000)
        try await publish(context)
        let redated = try await view(context, cache)
        precondition(redated.recentlyAddedTracks.first?.canonicalID == changedID)
        let beforeInsert = cache.buildCount
        let added = LocalTrackRecord(matchKey: "extra"); added.title = "New song"; added.duration = 200
        let newEntry = PlaylistEntry(position: 500, playlist: playlist); newEntry.record = added; context.insert(newEntry)
        try await publish(context)
        let inserted = try await view(context, cache)
        precondition(inserted.tracks.count == 501 && cache.buildCount == beforeInsert + 1)
        context.delete(newEntry)
        try await publish(context)
        let removed = try await view(context, cache)
        precondition(removed.tracks.count == 500)
        playlist.kind = .recentlyPlayed
        try await publish(context)
        let history = try await view(context, cache)
        precondition(history.tracks.isEmpty, "Recently played is excluded even when entry IDs are unchanged")
        playlist.kind = .playlist
        try await publish(context)
        let restored = try await view(context, cache)
        precondition(restored.tracks.count == 500)
        print("PASS: shared cache reuse, pure display values, natural ordering, commit rename/date invalidation, insertion, deletion and playlist membership changes")
    }

    @MainActor static func seedAndCheck(url: URL) async throws -> UUID {
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(url: url)])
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
        try await publish(context)
        let cache = PlaylistLibraryCache()
        var library = try await view(context, cache)
        precondition(library.tracks.count == 3 && !library.tracks.contains { $0.canonicalID == cached.canonicalID })
        precondition(library.tracks.first { $0.canonicalID == a.canonicalID }?.source == .qq,
                     "Saved QQ variant takes priority over an earlier saved NetEase variant")
        precondition(a.libraryPlayCount == 7)
        let album = library.albums.first { $0.tracks.contains { $0.canonicalID == a.canonicalID } }!
        precondition(album.fullAlbums.map(\.source) == [.qq, .netease])
        precondition(Set(album.fullAlbums.map(\.providerID)) == ["album-a", "album-b"])
        let savedID = a.identityRecord!.localID
        try LocalLibraryIdentityStore.reconcile(in: context)
        precondition(a.identityRecord!.localID == savedID)
        // Removing one source and one playlist must not remove the remaining favorite.
        for entry in entries where entry.playlist === playlist { context.delete(entry) }
        try context.save()
        entries = try context.fetch(FetchDescriptor<PlaylistEntry>())
        try await publish(context)
        library = try await view(context, cache)
        precondition(library.tracks.count == 1 && library.tracks[0].canonicalID == savedID)
        precondition(library.tracks[0].canonicalID == a.canonicalID, "Membership belongs to the entity independently of the selected provider")
        return savedID
    }
}
