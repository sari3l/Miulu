import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

@main struct LibraryBrowseProbe {
    @MainActor static func main() async throws {
        let fixture = try BrowseDTOFixture()
        defer { fixture.cleanup() }
        let context = fixture.context
        context.autosaveEnabled = false
        let playlist = Playlist(source: .mock, providerID: "fixture", name: "Fixture", isEditable: true)
        let favorites = Playlist(source: .mock, providerID: "favorites", name: "Favorites", kind: .favorites)
        let recent = Playlist(source: .mock, providerID: "recent", name: "Recent", kind: .recentlyPlayed)
        for value in [playlist, favorites, recent] { context.insert(value) }
        var artists: [LocalArtistRecord] = [], albums: [LocalAlbumRecord] = [], records: [LocalTrackRecord] = []
        for number in 0..<10 {
            let artist = LocalArtistRecord(matchKey: "artist-\(number)")
            artist.name = String(format: "Artist %02d", number)
            artist.isFavorite = number < 3
            artist.providerReferencesData = try JSONEncoder().encode([
                CatalogEntityID(source: .mock, kind: .artist, providerID: "mock-artist-\(number)")
            ])
            context.insert(artist); artists.append(artist)
        }
        for number in 0..<20 {
            let album = LocalAlbumRecord(matchKey: "album-\(number)")
            album.title = String(format: "Album %02d", number)
            album.artist = artists[number % 10]
            album.releaseDate = Date(timeIntervalSince1970: Double(number))
            album.isFavorite = number < 4
            context.insert(album); albums.append(album)
        }
        for number in 0..<1000 {
            let record = LocalTrackRecord(matchKey: "song-\(number)")
            record.title = String(format: "Song %04d", 1000 - number)
            record.album = albums[number / 50]
            record.albumName = record.album!.title
            record.artistNames = [record.album!.artist!.name]
            record.artists = [record.album!.artist!]
            record.trackNumber = number % 50 + 1
            record.duration = Double(100 + number)
            record.playCount = number % 13
            record.genreName = number % 2 == 0 ? "Jazz" : "Pop"
            let reference = CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: "\(number)"),
                                                  playbackID: "\(number)", providerType: nil, lyricID: nil, duration: record.duration)
            record.providerReferencesData = try JSONEncoder().encode([reference])
            context.insert(record); records.append(record)
            add(record, playlist, number, context)
            if number % 5 == 0 { add(record, favorites, number / 5, context) }
            if number < 200 { add(record, recent, number, context) }
        }
        try await fixture.publish()
        let old = LegacyBrowseSnapshotOracle(entries: try context.fetch(FetchDescriptor<PlaylistEntry>()))
        let cache = LibraryBrowseCache()
        let first = Task { @MainActor in await cache.load(in: context) }
        let second = Task { @MainActor in await cache.load(in: context) }
        await Task.yield()
        first.cancel()
        let firstResult = await first.value
        let secondResult = await second.value
        precondition(!firstResult && secondResult && cache.buildCount == 1, "Consumers share work and cancel independently")
        guard let index = cache.index else { fatalError("Missing index") }
        precondition(index.trackIDs == old.tracks.map(\.libraryIdentity))
        precondition(index.albumIDs == old.albums.map(\.id))
        precondition(index.artistIDs == old.artists.map(\.id))
        for group in old.albums { precondition(index.albumTracks[group.id] == group.tracks.map(\.libraryIdentity)) }
        let presentation = LibraryBrowsePresentation()
        await presentation.load(cache: cache, context: context, request: .init(kind: .artists, field: "name"))
        precondition(presentation.artists.count == 10 && presentation.albums.count == 20)
        precondition(presentation.albums.reduce(0) { $0 + $1.rows.count } == 1000, "Every song remains available")
        for _ in 0..<100 { _ = await cache.load(in: context) }
        precondition(cache.buildCount == 1)
        try compareSongs(index, old: old)
        try await compareRecentAndGenres(index, old: old, presentation: presentation, cache: cache, context: context)
        try compareAlbumsAndArtists(index, old: old)
        for album in old.albums {
            for query in ["", "Song 000", "Jazz", "none"] {
                let detail = try index.select(.init(kind: .album, query: query, selectedAlbumID: album.id))
                precondition(detail.albums.count == 1 && detail.albums[0].tracks == album.tracks.map(\.libraryIdentity))
                precondition(detail.tracks == album.tracks.filter { libraryTrackMatches($0, query: query) }.map(\.libraryIdentity))
                precondition(detail.fullAlbums[album.id] == album.fullAlbums)
            }
        }
        let missingAlbum = try index.select(.init(kind: .album, selectedAlbumID: "not-in-library"))
        precondition(missingAlbum.albums.isEmpty && missingAlbum.tracks.isEmpty)
        let artistID = artists[0].localID.uuidString
        await presentation.load(cache: cache, context: context,
            request: .init(kind: .artists, query: "Artist 00", field: "name", selectedArtistID: artistID))
        precondition(presentation.tracks.count == 100 && presentation.albums.count == 2)
        await presentation.load(cache: cache, context: context, request: .init(kind: .artists, favoritesOnly: true, field: "name"))
        precondition(presentation.artists.count == 3 && presentation.tracks.count == 300)
        await presentation.load(cache: cache, context: context, request: .init(kind: .albums, favoritesOnly: true))
        precondition(presentation.albums.count == 4)

        albums[19].title = "Renamed"
        try await fixture.publish()
        await presentation.load(cache: cache, context: context, request: .init(kind: .albums, query: "Renamed"))
        precondition(presentation.albums.count == 1 && presentation.albums[0].value.title == "Renamed")
        let build = cache.buildCount
        add(records[205], recent, 205, context)
        try await fixture.publish()
        _ = await cache.load(in: context)
        precondition(cache.buildCount == build, "Recent membership does not rebuild saved-library projections")
        precondition(cache.index?.trackIDs == index.trackIDs, "Recent membership remains excluded")
        for artist in artists {
            let variants = artist.providerIDs.map { artist.projection(source: $0.source) }
            precondition(variants.allSatisfy { $0.artworkURL == nil })
            artist.artworkCheckedAt = .now
            try await fixture.publish()
            _ = await cache.load(in: context)
        }
        precondition(cache.index?.trackIDs == index.trackIDs && cache.buildCount == build, "Mock artwork checks and their saves must not rebuild display projections")

        let statisticsBuilds = cache.buildCount
        let changedID = records[0].localID.uuidString
        let unchangedID = records[1].localID.uuidString
        let previousChangedTrack = cache.tracks[changedID]!
        let previousUnchangedTrack = cache.tracks[unchangedID]!
        let oldPlayCount = previousChangedTrack.libraryPlayCount
        records[0].playCount += 50
        try await fixture.publish()
        _ = await cache.load(in: context)
        precondition(cache.buildCount == statisticsBuilds, "Play statistics must not rebuild the full library")
        precondition(previousChangedTrack.libraryPlayCount == oldPlayCount,
                     "Existing display values remain immutable while a newer statistic is published")
        precondition(cache.tracks[changedID] !== previousChangedTrack
            && cache.tracks[changedID]?.libraryPlayCount == oldPlayCount + 50)
        precondition(cache.tracks[unchangedID] === previousUnchangedTrack, "Unchanged rows reuse their safe display values")
        let playSorted = try cache.index!.select(.init(kind: .songs, field: "plays", descending: true))
        precondition(playSorted.tracks.first == changedID)
        print("PASS: statistics-only publication updates play sorting and one changed row without mutating prior DTOs or rebuilding the library")

        // DTO publication deliberately isolates persistent edits from readers.
        // A live unsaved model graph must never leak into the presentation.
        let movedRecordID = records[998].localID
        let movingEntry = playlist.entries.first { $0.record?.localID == movedRecordID }!
        let publishedKey = presentation.key(cache: cache, context: context, request: .init(kind: .songs))
        movingEntry.playlist = recent
        _ = await cache.load(in: context)
        precondition(cache.index?.tracks[movedRecordID.uuidString] != nil,
                     "Unsaved membership stays at the published revision")
        precondition(presentation.key(cache: cache, context: context, request: .init(kind: .songs)) == publishedKey)
        try await fixture.publish()
        _ = await cache.load(in: context)
        precondition(cache.index?.tracks[movedRecordID.uuidString] == nil)
        precondition(presentation.key(cache: cache, context: context, request: .init(kind: .songs)) != publishedKey)
        movingEntry.playlist = playlist
        _ = await cache.load(in: context)
        precondition(cache.index?.tracks[movedRecordID.uuidString] == nil)
        try await fixture.publish()
        _ = await cache.load(in: context)
        precondition(cache.index?.tracks[movedRecordID.uuidString] != nil)
        print("PASS: unsaved membership remains isolated; real snapshot publication removes/restores saved membership")

        let oldEntry = playlist.entries.first { $0.record === records[999] }!
        context.delete(oldEntry)
        let replacement = LocalTrackRecord(matchKey: "replacement")
        replacement.title = "Replacement"
        replacement.album = albums[19]
        replacement.artistNames = [artists[9].name]
        replacement.artists = [artists[9]]
        context.insert(replacement)
        add(replacement, playlist, 999, context)
        try await fixture.publish()
        _ = await cache.load(in: context)
        precondition(cache.index?.tracks[replacement.localID.uuidString]?.title == "Replacement")
        precondition(cache.index?.tracks[records[999].localID.uuidString] == nil)
        await presentation.load(cache: cache, context: context,
            request: .init(kind: .album, query: "Replacement", selectedAlbumID: albums[19].localID.uuidString))
        precondition(presentation.albums.count == 1 && presentation.albums[0].group.tracks.count == 50)
        precondition(presentation.tracks.map(\.name) == ["Replacement"], "Album detail refreshes filtered tracks after a same-count membership replacement")
        artists[0].isFavorite = false
        try await fixture.publish()
        await presentation.load(cache: cache, context: context, request: .init(kind: .artists, favoritesOnly: true, field: "name"))
        precondition(presentation.artists.count == 2)

        let cancelled = LibraryBrowseCache()
        let task = Task { @MainActor in await cancelled.load(in: context) }
        await Task.yield(); task.cancel()
        let cancelledResult = await task.value
        precondition(!cancelledResult)
        let retry = await cancelled.load(in: context)
        precondition(retry && cancelled.index?.tracks.count == 1000)
        let changing = LibraryBrowseCache()
        let changingLoad = Task { @MainActor in await changing.load(in: context) }
        try await Task.sleep(for: .milliseconds(2))
        albums[1].title = "Saved during preparation"
        try await fixture.publish()
        let changedResult = await changingLoad.value
        // If the old build wins the race it is invalidated at publication; if
        // publication wins, its revision check rejects that obsolete result.
        precondition(!changedResult || !changing.isCurrent(in: context), "Old revision cannot remain current after publication")
        let changedRetry = await changing.load(in: context)
        precondition(changedRetry && changing.index?.albums[albums[1].localID.uuidString]?.title == "Saved during preparation")
        let otherFixture = try BrowseDTOFixture()
        defer { otherFixture.cleanup() }
        let otherContext = otherFixture.context
        try await otherFixture.publish()
        let switching = LibraryBrowseCache()
        let stale = Task { @MainActor in await switching.load(in: context) }
        await Task.yield()
        let newContext = await switching.load(in: otherContext)
        _ = await stale.value
        precondition(newContext && switching.index?.tracks.isEmpty == true)
        let queryRace = Task { @MainActor in await presentation.load(cache: cache, context: context, request: .init(kind: .songs, query: "Song")) }
        await Task.yield()
        await presentation.load(cache: cache, context: context, request: .init(kind: .songs, query: "Replacement"))
        await queryRace.value
        precondition(presentation.tracks.map(\.name) == ["Replacement"])
        try await compareFilteredLegacyAlbumSources()
        try await compareSparseAlbumArtistFallback()
        print("PASS: full 1000-song content, shared browse build, every song/artist/album sort/direction/filter equivalent, migrated canonical album sources, published rename/favorite/membership refresh, recent exclusion, consumer cancellation/retry, stale source/context/query isolation")
    }

    @MainActor static func compareRecentAndGenres(_ index: LibraryBrowseIndex, old: LegacyBrowseSnapshotOracle,
        presentation: LibraryBrowsePresentation, cache: LibraryBrowseCache, context: ModelContext) async throws {
        let now = Date(timeIntervalSince1970: 1791504000)
        for query in ["", "Artist 00", "Song 000", "Jazz", "none"] {
            let request = LibraryBrowseRequest(kind: .recentlyAdded, query: query, groupingDay: now, timeZoneID: "Asia/Shanghai")
            let result = try index.select(request)
            let expected = old.recentlyAddedTracks.filter { libraryTrackMatches($0, query: query) }.map(\.libraryIdentity)
            precondition(result.tracks == expected, "Recent sorting/filtering changed")
            precondition(result.recentGroups.flatMap(\.tracks) == expected, "Grouping must preserve complete playback order")
            await presentation.load(cache: cache, context: context, request: request)
            precondition(presentation.tracks.map(\.libraryIdentity) == expected)
            precondition(presentation.recentGroups.flatMap(\.tracks).map(\.libraryIdentity) == expected)
        }
        for genre in ["Jazz", "Pop", "Song", "Album 01", "missing"] {
            let request = LibraryBrowseRequest(kind: .genre, genreName: genre)
            let matches = old.tracks.filter { $0.genreName == genre || $0.name.contains(genre) || $0.albumName.contains(genre) }
            let expected = (matches.isEmpty ? old.tracks : matches).map(\.libraryIdentity)
            let result = try index.select(request)
            precondition(result.tracks == expected, "Genre matching/fallback changed")
            await presentation.load(cache: cache, context: context, request: request)
            precondition(presentation.tracks.map(\.libraryIdentity) == expected)
            precondition(presentation.recentGroups.isEmpty, "Changing destination drops previous grouping")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let day = calendar.startOfDay(for: now)
        precondition(LibraryRecentPeriod(date: day, now: day, currentYear: 2026, calendar: calendar) == .today)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: day)!
        precondition(LibraryRecentPeriod(date: yesterday, now: day, currentYear: 2026, calendar: calendar) == .currentYear(2026))
        let prior = calendar.date(byAdding: .year, value: -1, to: day)!
        precondition(LibraryRecentPeriod(date: prior, now: day, currentYear: 2026, calendar: calendar) == .year(2025))
        let request = LibraryBrowseRequest(kind: .recentlyAdded, groupingDay: now)
        await presentation.load(cache: cache, context: context, request: request)
        for _ in 0..<100 { await presentation.load(cache: cache, context: context, request: request) }
        print("PASS: recent full queue/date ordering/search/grouping, day/year boundaries, genre exact/name/album/fallback behavior and shared cached presentations")
    }

    @MainActor static func add(_ record: LocalTrackRecord, _ playlist: Playlist, _ position: Int, _ context: ModelContext) {
        let entry = PlaylistEntry(position: position, addedAt: Date(timeIntervalSince1970: Double(position)), playlist: playlist)
        entry.record = record; context.insert(entry)
    }

    @MainActor static func compareSongs(_ index: LibraryBrowseIndex, old: LegacyBrowseSnapshotOracle) throws {
        for query in ["", "Artist 00", "Song 000", "Jazz", "none"] {
            for favorite in [false, true] {
                for field in ["title", "artist", "album", "duration", "plays", "added", "favorite"] {
                    for descending in [false, true] {
                        let candidates = old.tracks.filter { (!favorite || $0.isFavorite) && libraryTrackMatches($0, query: query) }
                        let expected = candidates.sorted { lhs, rhs in
                            func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult { lhs == rhs ? .orderedSame : (lhs < rhs ? .orderedAscending : .orderedDescending) }
                            let order: ComparisonResult
                            switch field {
                            case "artist": order = lhs.artistName.localizedStandardCompare(rhs.artistName)
                            case "album": order = lhs.albumName.localizedStandardCompare(rhs.albumName)
                            case "duration": order = compare(lhs.displayDuration, rhs.displayDuration)
                            case "plays": order = compare(lhs.libraryPlayCount, rhs.libraryPlayCount)
                            case "added": order = compare(old.addedDates[lhs.libraryIdentity] ?? lhs.addedAt, old.addedDates[rhs.libraryIdentity] ?? rhs.addedAt)
                            case "favorite": order = compare(lhs.isFavorite ? 1 : 0, rhs.isFavorite ? 1 : 0)
                            default: order = lhs.name.localizedStandardCompare(rhs.name)
                            }
                            if order != .orderedSame { return order == (descending ? .orderedDescending : .orderedAscending) }
                            let title = lhs.name.localizedStandardCompare(rhs.name)
                            return title == .orderedSame ? lhs.localID.uuidString < rhs.localID.uuidString : title == .orderedAscending
                        }.map(\.libraryIdentity)
                        let actual = try index.select(.init(kind: .songs, query: query, favoritesOnly: favorite, field: field, descending: descending)).tracks
                        precondition(actual == expected, "Song query/order mismatch: \(query), \(field), \(favorite), \(descending)")
                    }
                }
            }
        }
    }

    @MainActor static func compareAlbumsAndArtists(_ index: LibraryBrowseIndex, old: LegacyBrowseSnapshotOracle) throws {
        func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
            lhs == rhs ? .orderedSame : (lhs < rhs ? .orderedAscending : .orderedDescending)
        }
        for query in ["", "Artist 00", "Album 00", "Song 000", "Jazz", "none", " "] {
            for favorite in [false, true] {
                for descending in [false, true] {
                    for field in ["title", "artist", "releaseDate"] {
                        let expected = old.albums.filter {
                            (!favorite || $0.album?.identityRecord?.isFavorite == true)
                                && (query.isEmpty || MusicDisplayText.matches($0.title, query: query)
                                    || MusicDisplayText.matches($0.artistName, query: query))
                        }.sorted { lhs, rhs in
                            let order: ComparisonResult
                            switch field {
                            case "artist": order = lhs.artistName.localizedStandardCompare(rhs.artistName)
                            case "releaseDate": order = compare(lhs.album?.releaseDate ?? .distantPast, rhs.album?.releaseDate ?? .distantPast)
                            default: order = lhs.title.localizedStandardCompare(rhs.title)
                            }
                            return order == .orderedSame ? lhs.id < rhs.id : order == (descending ? .orderedDescending : .orderedAscending)
                        }
                        let actual = try index.select(.init(kind: .albums, query: query, favoritesOnly: favorite,
                                                           field: field, descending: descending))
                        precondition(actual.albums.map(\.id) == expected.map(\.id), "Album filter/order mismatch")
                        for (actual, expected) in zip(actual.albums, expected) {
                            precondition(actual.tracks == expected.tracks.map(\.libraryIdentity))
                        }
                    }
                    for field in ["name", "trackCount"] {
                        let artists = old.artists.filter {
                            (!favorite || $0.record?.isFavorite == true) && (query.isEmpty
                                || MusicDisplayText.matches($0.name, query: query)
                                || $0.tracks.contains { libraryTrackMatches($0, query: query) })
                        }.sorted { lhs, rhs in
                            let order = field == "name" ? lhs.name.localizedStandardCompare(rhs.name)
                                : compare(lhs.tracks.count, rhs.tracks.count)
                            return order == .orderedSame ? lhs.id < rhs.id : order == (descending ? .orderedDescending : .orderedAscending)
                        }
                        for selectedID in [nil, old.artists.first?.id, "removed-artist"] {
                            let selected = artists.first { $0.id == selectedID }
                            let visible = favorite ? Set(artists.flatMap { $0.tracks.map(\.libraryIdentity) }) : nil
                            let candidates = selected?.tracks ?? old.tracks.filter { visible?.contains($0.libraryIdentity) ?? true }
                            let tracks = selected.map { MusicDisplayText.matches($0.name, query: query) } == true
                                ? candidates : candidates.filter { libraryTrackMatches($0, query: query) }
                            let albums = LegacyBrowseSnapshotOracle.albums(in: tracks)
                            let actual = try index.select(.init(kind: .artists, query: query, favoritesOnly: favorite,
                                field: field, descending: descending, selectedArtistID: selectedID))
                            precondition(actual.artists == artists.map(\.id) && actual.selectedArtistID == selected?.id,
                                         "Artist filter/order mismatch")
                            precondition(actual.tracks == tracks.map(\.libraryIdentity), "Artist visible queue mismatch")
                            precondition(actual.albums.map(\.id) == albums.map(\.id), "Artist album groups mismatch")
                            for (actual, expected) in zip(actual.albums, albums) {
                                precondition(actual.tracks == expected.tracks.map(\.libraryIdentity))
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor static func compareFilteredLegacyAlbumSources() async throws {
        let fixture = try BrowseDTOFixture()
        defer { fixture.cleanup() }
        let context = fixture.context
        context.autosaveEnabled = false
        let playlist = Playlist(source: .mock, providerID: "legacy", name: "Legacy", isEditable: true)
        let identity = LocalAlbumRecord(matchKey: "same-legacy-album")
        context.insert(playlist); context.insert(identity)
        for (number, source) in [CatalogSource.qq, .netease].enumerated() {
            let album = Album(source: source, providerID: "album-\(source)", name: "Shared album")
            album.localRecord = identity
            context.insert(album)
            let track = Track(source: source, providerID: "track-\(source)", playbackID: "track-\(source)",
                              name: number == 0 ? "Keep this" : "Exclude this", artistNames: ["Singer"],
                              albumName: "Shared album", duration: 120, trackNumber: number + 1, album: album)
            context.insert(track)
            context.insert(PlaylistEntry(position: number, playlist: playlist, track: track))
        }
        // The read graph accepts canonical records after the actual startup
        // migration, never pre-migration provider cache rows.
        try await LibraryPersistence.withExclusiveAccess(in: context) {
            try LocalLibraryIdentityStore.reconcile(in: context)
            try LocalEntityStore.migrate(in: context)
        }
        try await fixture.publish()
        let old = LegacyBrowseSnapshotOracle(entries: try context.fetch(FetchDescriptor<PlaylistEntry>()))
        precondition(old.albums.count == 1 && old.albums[0].fullAlbums.count == 2)
        let cache = LibraryBrowseCache(), presentation = LibraryBrowsePresentation()
        for query in ["", "Keep", "Exclude"] {
            await presentation.load(cache: cache, context: context, request: .init(kind: .artists, query: query, field: "name"))
            let expected = LegacyBrowseSnapshotOracle.albums(in: old.tracks.filter { libraryTrackMatches($0, query: query) })
            precondition(presentation.albums.count == expected.count)
            for (actual, expected) in zip(presentation.albums, expected) {
                precondition(actual.fullAlbums == expected.fullAlbums, "Full-album links must match only the selected songs and preserve source order")
            }
        }
        precondition(presentation.albums.first?.fullAlbums.count == 2, "Canonical album identity retains both provider endpoints after filtering")
        for query in ["", "Keep", "Exclude", "none"] {
            await presentation.load(cache: cache, context: context,
                request: .init(kind: .album, query: query, selectedAlbumID: old.albums[0].id))
            precondition(presentation.albums.count == 1 && presentation.albums[0].group.tracks.count == 2)
            precondition(presentation.albums[0].fullAlbums == old.albums[0].fullAlbums,
                         "Detail search retains the complete album's source links")
            precondition(presentation.tracks.map(\.libraryIdentity) == old.albums[0].tracks.filter {
                libraryTrackMatches($0, query: query)
            }.map(\.libraryIdentity))
        }
    }
    @MainActor static func compareSparseAlbumArtistFallback() async throws {
        let fixture = try BrowseDTOFixture()
        defer { fixture.cleanup() }
        let context = fixture.context
        let playlist = Playlist(source: .mock, providerID: "sparse-artist", name: "Sparse artist")
        let artist = LocalArtistRecord(matchKey: "sparse-album-artist")
        artist.name = "Album-only Artist"
        let album = LocalAlbumRecord(matchKey: "sparse-album")
        album.title = "Sparse Album"
        album.artist = artist
        context.insert(playlist)
        context.insert(artist)
        context.insert(album)
        let sparse = LocalTrackRecord(matchKey: "sparse-track")
        sparse.title = "Sparse Song"
        sparse.albumName = album.title
        sparse.album = album
        // No direct credits: the old display getter falls back to album.artist.
        precondition(sparse.artistNames.isEmpty && sparse.artists.isEmpty)
        let reference = CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: "sparse"),
            playbackID: "sparse", providerType: nil, lyricID: nil, duration: 180)
        sparse.providerReferencesData = try JSONEncoder().encode([reference])
        context.insert(sparse)
        add(sparse, playlist, 0, context)
        let explicit = LocalTrackRecord(matchKey: "explicit-track")
        explicit.title = "Explicit Song"
        explicit.artistNames = ["Zebra Singer"]
        context.insert(explicit)
        add(explicit, playlist, 1, context)
        try await fixture.publish()
        let old = LegacyBrowseSnapshotOracle(entries: try context.fetch(FetchDescriptor<PlaylistEntry>()))
        let oldTrack = old.tracks.first { $0.libraryIdentity == sparse.localID.uuidString }!
        precondition(oldTrack.artistName == "Album-only Artist", "The independent legacy getter must exercise album-artist fallback")
        let cache = LibraryBrowseCache(), presentation = LibraryBrowsePresentation()
        let loaded = await cache.load(in: context)
        precondition(loaded)
        guard let index = cache.index else { preconditionFailure("Missing sparse fixture index") }
        precondition(index.tracks[sparse.localID.uuidString]?.artist == oldTrack.artistName,
                     "Artist search/sort scalar must match the actual display getter for sparse metadata")
        let matches = try index.select(.init(kind: .songs, query: "Album-only Artist"))
        precondition(matches.tracks == [sparse.localID.uuidString], "Album-only artist credit remains searchable")
        for descending in [false, true] {
            let expected = old.tracks.sorted {
                $0.artistName.localizedStandardCompare($1.artistName) == (descending ? .orderedDescending : .orderedAscending)
            }.map(\.libraryIdentity)
            let sorted = try index.select(.init(kind: .songs, field: "artist", descending: descending))
            precondition(sorted.tracks == expected, "Sparse album artist participates in both artist sort directions")
        }
        await presentation.load(cache: cache, context: context, request: .init(kind: .songs, query: "Album-only Artist"))
        precondition(presentation.tracks.map(\.artistName) == [oldTrack.artistName])
        print("PASS: sparse track credits fall back to album artist consistently in display, search and both artist-sort directions")
    }

}
