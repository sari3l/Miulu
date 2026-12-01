import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}

@main struct RecentlyPlayedProbe {
    static func log(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }

    static func verify(_ condition: @autoclosure () -> Bool, _ message: String = "Check failed",
                       file: StaticString = #filePath, line: UInt = #line) {
        guard condition() else {
            FileHandle.standardError.write(Data(("FAIL \(file):\(line): \(message)\n").utf8))
            exit(1)
        }
    }

    @MainActor static func main() async throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        try await checkHistory(url: url)
        try checkReload(url: url)
        if CommandLine.arguments.count > 2 {
            try checkMigration(url: URL(fileURLWithPath: CommandLine.arguments[2]))
        }
        try checkLimit()
        let canonicalDirectory = url.deletingLastPathComponent()
        try checkCanonicalNewest(url: canonicalDirectory.appendingPathComponent("canonical-newest.store"))
        try checkCanonicalPriority(url: canonicalDirectory.appendingPathComponent("canonical-priority.store"))
        try checkCanonicalFallback(url: canonicalDirectory.appendingPathComponent("canonical-fallback.store"))
        try checkCanonicalLimit(url: canonicalDirectory.appendingPathComponent("canonical-limit.store"))
        try checkCanonicalReadOnly(url: canonicalDirectory.appendingPathComponent("canonical-benchmark.store"))
        checkLayout()
        try await checkAlbumDestination()
        log("PASS: recent recording identity, legacy duplicate cleanup, counts, newest order, persistence, 200-song limit, album aggregation, square layouts and navigation identities")
    }

    @MainActor static func checkAlbumDestination() async throws {
        let album = Album(source: .netease, providerID: "album-123", name: "雨爱")
        let record = LocalAlbumRecord(matchKey: "album-test")
        album.localRecord = record
        let snapshot = MusicTrackSnapshot(source: .netease, catalogID: "song", playbackID: "song",
            title: "雨爱", artists: ["杨丞琳"], album: "雨爱", pictureID: "https://example.com/old.jpg",
            lyricID: nil, duration: 240)
        let nativeID = CatalogEntityID(source: .netease, kind: .album, providerID: "album-123")
        let local = HomeRecentlyPlayedAlbumDestination.resolve(album: album, snapshot: snapshot,
            catalogAlbumID: nativeID, title: "雨爱", artworkURL: "https://example.com/current.jpg")
        guard case .local(let id) = local else { preconditionFailure("A linked album should open the local record") }
        verify(id == record.localID && id != album.localID,
                     "The local page queries durable record identity, never the legacy projection UUID")

        album.localRecord = nil
        let remote = HomeRecentlyPlayedAlbumDestination.resolve(album: album, snapshot: snapshot,
            catalogAlbumID: nativeID, title: "雨爱", artworkURL: "https://example.com/current.jpg")
        guard case .catalog(let resolved) = remote else {
            preconditionFailure("A legacy album without a durable record must fall back to catalogue detail")
        }
        verify(resolved.id == nativeID, "A display-only album snapshot must not replace a known provider identity")
        verify(resolved.artworkURL == "https://example.com/current.jpg",
                     "The detail should keep the clicked recent cover throughout the transition")
        verify(resolved.artistNames == ["杨丞琳"])

        let store = try container()
        let context = ModelContext(store)
        context.autosaveEnabled = false
        record.title = "雨爱"
        record.providerReferencesData = try JSONEncoder().encode([nativeID])
        context.insert(record)
        try context.save()
        try await LibraryReadStore.reload(in: context)
        let read = LibraryReadStore.shared(in: context).snapshot
        let displayAlbum = read.displayAlbum(id: record.localID)!
        verify(displayAlbum.modelContext == nil && displayAlbum.identityRecord == nil,
               "Recent navigation consumes a detached DTO album")
        let published = HomeRecentlyPlayedAlbumDestination.resolve(album: displayAlbum, snapshot: snapshot,
            catalogAlbumID: nativeID, title: "雨爱", artworkURL: "https://example.com/current.jpg")
        guard case .local(let publishedID) = published else { preconditionFailure("A DTO album retains its canonical destination") }
        verify(publishedID == record.localID)
        log("PASS: recent navigation preserves provider fallback and published canonical identity without retaining persistent models")
    }

    @MainActor static func container(url: URL? = nil) throws -> ModelContainer {
        let configuration = url.map { ModelConfiguration(url: $0) } ?? ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: Schema(MiuluSchema.models), configurations: [configuration])
    }

    @MainActor static func track(_ id: String, source: CatalogSource = .netease,
                                title: String = "雨爱", duration: Double = 260) -> Track {
        Track(source: source, providerID: id, playbackID: id, name: title, artistNames: ["杨丞琳"],
              albumID: "rain", albumName: "雨爱", pictureID: "https://example.com/rain.jpg", duration: duration)
    }

    @MainActor static func checkHistory(url: URL) async throws {
        let store = try container(url: url)
        let context = ModelContext(store)
        let playlist = Playlist(source: .mock, providerID: "recent", name: "最近播放", kind: .recentlyPlayed)
        let first = track("rain"), duplicate = track("rain"), otherSource = track("rain-qq", source: .qq)
        let live = track("live", title: "雨爱 (Live)")
        let otherDuration = track("different-recording", duration: 300)
        first.playCount = 3
        duplicate.playCount = 2
        otherSource.playCount = 4
        let old = Date(timeIntervalSince1970: 100)
        let newest = Date(timeIntervalSince1970: 500)
        for (offset, song) in [first, first, live, duplicate, otherDuration, otherSource].enumerated() {
            let date = song === otherSource ? newest : old.addingTimeInterval(Double(offset))
            context.insert(PlaylistEntry(position: offset, addedAt: date, lastPlayedAt: date, playlist: playlist, track: song))
        }
        RecentPlaybackHistory.normalize(playlist, in: context)
        try context.save()
        verify(playlist.entries.count == 3, "Same provider duplicates and cross-source copies collapse; Live and differing recordings stay separate")
        verify(playlist.orderedTracks.first === otherSource, "Newest playback keeps its provider and cover")
        verify(playlist.orderedEntries.first?.recentPlayCount == 9, "Counters sum unique tracks, not duplicate rows")
        verify(first.playCount == 3 && duplicate.playCount == 2 && otherSource.playCount == 4)
        let trackCount = try context.fetchCount(FetchDescriptor<Track>())
        verify(trackCount == 5, "Cleanup only removes history membership")
        RecentPlaybackHistory.normalize(playlist, in: context)
        verify(!context.hasChanges, "Repeated cleanup should not rewrite or recount history")

        RecentPlaybackHistory.record(first, in: playlist, context: context, playedAt: newest.addingTimeInterval(10))
        verify(playlist.entries.count == 3 && playlist.orderedTracks.first === first)
        verify(playlist.orderedEntries.first?.recentPlayCount == 10 && first.playCount == 4)
        RecentPlaybackHistory.record(live, in: playlist, context: context, playedAt: newest.addingTimeInterval(20))
        verify(playlist.orderedTracks.first === live && playlist.orderedEntries.first?.recentPlayCount == 2)

        let linked = track("known-alias", source: .qq, title: "A different display title", duration: 0)
        let identity = LocalTrackRecord(matchKey: "explicit-mapping")
        context.insert(identity)
        first.localRecord = identity
        linked.localRecord = identity
        context.insert(linked)
        RecentPlaybackHistory.record(linked, in: playlist, context: context, playedAt: newest.addingTimeInterval(30))
        verify(playlist.entries.count == 3 && playlist.orderedTracks.first === linked)
        verify(playlist.orderedEntries.first?.recentPlayCount == 11, "Known identities override display metadata")
        // Preserve the writer's legacy identity/count assertions above. The UI
        // now reads post-migration canonical data, so materialize this normalized
        // fixture before crossing the actual saved DTO publication boundary.
        try prepareCanonicalReadFixture(playlist, in: context)
        try context.save()
        try await LibraryReadStore.reload(in: context)
        let read = LibraryReadStore.shared(in: context).snapshot
        let layout = RecentlyPlayedArtworkLayout.make(from: read.recentEntries, snapshot: read)
        verify(layout.tiles.count == 1 && layout.tiles[0].artwork.playCount == 14,
                     "Several recordings from one album contribute to one cover")
        try context.save()
    }

    /// Test fixture migration only: canonicalize the already asserted legacy
    /// writer output before testing the read consumer. Counts/positions/entry IDs
    /// and provider endpoints come from those normalized rows and remain intact.
    @MainActor static func prepareCanonicalReadFixture(_ playlist: Playlist, in context: ModelContext) throws {
        for entry in playlist.entries {
            guard let track = entry.resolvedTrack else { continue }
            let record = entry.record ?? track.identityRecord ?? LocalTrackRecord(matchKey: "recent-read-\(entry.localID)")
            record.title = track.name; record.artistNames = track.artistNames
            record.albumName = track.albumName; record.artworkURL = track.coverURL
            record.duration = track.duration
            record.providerReferencesData = try JSONEncoder().encode([track.providerReference])
            context.insert(record)
            entry.record = record
            entry.providerReferenceData = try JSONEncoder().encode(track.providerReference)
        }
    }

    @MainActor static func checkReload(url: URL) throws {
        let store = try container(url: url)
        let context = ModelContext(store)
        let playlist = try context.fetch(FetchDescriptor<Playlist>()).first!
        verify(playlist.orderedEntries.map(\.recentPlayCount) == [11, 2, 1])
        RecentPlaybackHistory.normalize(playlist, in: context)
        verify(playlist.entries.count == 3 && !context.hasChanges)
    }

    @MainActor static func checkMigration(url: URL) throws {
        let store = try container(url: url)
        let context = ModelContext(store)
        let playlist = try context.fetch(FetchDescriptor<Playlist>()).first!
        verify(playlist.entries.count == 2 && playlist.entries.allSatisfy { $0.recentPlayCount == 0 })
        RecentPlaybackHistory.normalize(playlist, in: context)
        try context.save()
        verify(playlist.entries.count == 1 && playlist.entries[0].recentPlayCount == 5,
                     "An actual pre-counter store must migrate without dropping listens")
        log("PASS: automatic migration from the old SwiftData schema")
    }

    @MainActor static func checkLimit() throws {
        let store = try container()
        let context = ModelContext(store)
        let playlist = Playlist(source: .mock, providerID: "limit", name: "最近播放", kind: .recentlyPlayed)
        for index in 0..<205 {
            let song = track("\(index)", title: "Song \(index)")
            let entry = PlaylistEntry(position: index, addedAt: Date(timeIntervalSince1970: Double(index)), playlist: playlist, track: song)
            entry.recentPlayCount = 1
            context.insert(entry)
        }
        RecentPlaybackHistory.normalize(playlist, in: context)
        verify(playlist.entries.count == 200)
        verify(playlist.orderedTracks.first?.name == "Song 204" && playlist.orderedTracks.last?.name == "Song 5")
        verify(playlist.orderedEntries.map(\.position) == Array(0..<200))
    }

    @MainActor static func reference(_ source: CatalogSource, _ id: String) -> CatalogTrackReference {
        CatalogTrackReference(id: CatalogEntityID(source: source, kind: .track, providerID: id),
                              playbackID: id, providerType: nil, lyricID: id, duration: 240)
    }

    @MainActor static func canonical(_ id: String, title: String, references: [CatalogTrackReference],
                                     in context: ModelContext) throws -> LocalTrackRecord {
        let record = LocalTrackRecord(matchKey: id)
        record.title = title
        record.artistNames = ["Canonical Artist"]
        record.albumName = "Canonical Album"
        record.duration = 240
        record.playCount = 41
        record.providerReferencesData = try JSONEncoder().encode(references)
        context.insert(record)
        return record
    }

    @MainActor static func entry(_ record: LocalTrackRecord, count: Int, position: Int, date: Double,
                                 reference: CatalogTrackReference? = nil, playlist: Playlist,
                                 in context: ModelContext) throws -> PlaylistEntry {
        let entry = PlaylistEntry(position: position, addedAt: Date(timeIntervalSince1970: date),
                                  lastPlayedAt: Date(timeIntervalSince1970: date), playlist: playlist)
        entry.record = record
        entry.recentPlayCount = count
        entry.providerReferenceData = try reference.map { try JSONEncoder().encode($0) }
        context.insert(entry)
        return entry
    }

    @MainActor static func checkCanonicalNewest(url: URL) throws {
        var winningID: UUID?
        let source = reference(.netease, "newest-endpoint")
        var expectedReference: Data?
        do {
            let store = try container(url: url)
            let context = ModelContext(store)
            context.autosaveEnabled = false
            let playlist = Playlist(source: .mock, providerID: "newest", name: "最近播放", kind: .recentlyPlayed)
            let record = try canonical("newest-record", title: "Recording", references: [reference(.qq, "preferred"), source], in: context)
            let old = try entry(record, count: 3, position: 0, date: 100, reference: reference(.qq, "preferred"), playlist: playlist, in: context)
            let newest = try entry(record, count: 2, position: 1, date: 500, reference: source, playlist: playlist, in: context)
            expectedReference = newest.providerReferenceData
            let decodedReference = try JSONDecoder().decode(CatalogTrackReference.self, from: expectedReference!)
            verify(decodedReference == source, "The fixture's newest entry must carry its requested provider endpoint")
            try context.save()
            RecentPlaybackHistory.normalize(playlist, in: context)
            verify(playlist.entries.count == 1 && playlist.entries.first === newest && old.isDeleted)
            verify(newest.recentPlayCount == 5 && newest.providerReferenceData == expectedReference)
            verify(newest.lastPlayedAt == Date(timeIntervalSince1970: 500) && record.playCount == 41)
            winningID = newest.localID
            try context.save()
        }
        let store = try container(url: url)
        let context = ModelContext(store)
        context.autosaveEnabled = false
        let playlist = try context.fetch(FetchDescriptor<Playlist>()).first!
        RecentPlaybackHistory.normalize(playlist, in: context)
        verify(playlist.entries.first?.localID == winningID && playlist.entries.first?.providerReferenceData == expectedReference)
        verify(!context.hasChanges)
        log("PASS: SQLite canonical normalization preserves the newest entry UUID, endpoint and timestamp across reopening")
    }

    @MainActor static func checkCanonicalPriority(url: URL) throws {
        var expectedEntryIDs: [UUID] = []
        var expectedReferences: [Data?] = []
        do {
            let store = try container(url: url)
            let context = ModelContext(store)
            context.autosaveEnabled = false
            let playlist = Playlist(source: .mock, providerID: "canonical-priority", name: "最近播放", kind: .recentlyPlayed)
            let netease = reference(.netease, "shared-provider")
            let qq = reference(.qq, "alternate-provider")
            let first = try canonical("first", title: "Same title", references: [netease, qq], in: context)
            let separate = try canonical("separate", title: "Same title", references: [netease, qq], in: context)
            let lifetime = track("lifetime")
            lifetime.playCount = 7
            lifetime.localRecord = first
            context.insert(lifetime)
            let newest = try entry(first, count: 3, position: 0, date: 500, reference: qq, playlist: playlist, in: context)
            let older = try entry(first, count: 2, position: 2, date: 100, reference: netease, playlist: playlist, in: context)
            let other = try entry(separate, count: 5, position: 1, date: 450, reference: qq, playlist: playlist, in: context)
            let expectedNetease = older.providerReferenceData
            let expectedQQ = other.providerReferenceData
            let decodedNetease = try JSONDecoder().decode(CatalogTrackReference.self, from: expectedNetease!)
            let decodedQQ = try JSONDecoder().decode(CatalogTrackReference.self, from: expectedQQ!)
            verify(decodedNetease == netease && decodedQQ == qq)
            try context.save()
            RecentPlaybackHistory.normalize(playlist, prioritizing: older, in: context)
            verify(playlist.entries.count == 2 && playlist.orderedEntries.first === older,
                         "An explicitly prioritized older row must survive and sort first")
            verify(newest.isDeleted && older.recentPlayCount == 5 && other.recentPlayCount == 5,
                         "Same-record cross-provider rows sum, distinct records with identical provider/title stay separate")
            verify(older.providerReferenceData == expectedNetease && other.providerReferenceData == expectedQQ,
                         "Keep the winning entry's exact endpoint, not the record's preferred provider")
            verify(older.lastPlayedAt == Date(timeIntervalSince1970: 100), "Priority must not invent a listen timestamp")
            verify(first.playCount == 41 && separate.playCount == 41 && lifetime.playCount == 7,
                         "Normalization must not change recording or legacy track lifetime counters")
            try context.save()
            // After the one-call priority is consumed, normal newest order is restored.
            RecentPlaybackHistory.normalize(playlist, in: context)
            try context.save()
            expectedEntryIDs = playlist.orderedEntries.map(\.localID)
            expectedReferences = playlist.orderedEntries.map(\.providerReferenceData)
            verify(expectedEntryIDs == [other.localID, older.localID])
            for _ in 0..<3 { RecentPlaybackHistory.normalize(playlist, in: context) }
            verify(!context.hasChanges, "Stable canonical cleanup must not write any fields")
        }
        let reopened = try container(url: url)
        let context = ModelContext(reopened)
        context.autosaveEnabled = false
        let playlist = try context.fetch(FetchDescriptor<Playlist>()).first!
        for _ in 0..<3 { RecentPlaybackHistory.normalize(playlist, in: context) }
        verify(!context.hasChanges && playlist.orderedEntries.map(\.localID) == expectedEntryIDs)
        verify(playlist.orderedEntries.map(\.providerReferenceData) == expectedReferences)
        let recordCount = try context.fetchCount(FetchDescriptor<LocalTrackRecord>())
        let lifetimeCount = try context.fetch(FetchDescriptor<Track>()).first?.playCount
        verify(recordCount == 2 && lifetimeCount == 7)
        log("PASS: SQLite canonical priority, cross-provider counters, distinct durable records, provider retention, lifetime counters and reopen idempotence")
    }

    @MainActor static func checkCanonicalFallback(url: URL) throws {
        do {
            let store = try container(url: url)
            let context = ModelContext(store)
            context.autosaveEnabled = false
            let playlist = Playlist(source: .mock, providerID: "fallback", name: "最近播放", kind: .recentlyPlayed)
            let ordinary = try canonical("ordinary", title: "Canonical", references: [reference(.qq, "canonical")], in: context)
            let positive = try entry(ordinary, count: 6, position: 1, date: 400, playlist: playlist, in: context)
            let zero = try entry(ordinary, count: 0, position: 2, date: 350, playlist: playlist, in: context)
            let legacy = track("legacy", title: "Legacy title")
            legacy.playCount = 8
            let blank = try canonical("blank-with-legacy", title: "", references: [], in: context)
            // A blank record must not replace its still-unmigrated Track metadata/identity.
            let linked = try canonical("legacy-identity", title: "Legacy title", references: [reference(.netease, "legacy")], in: context)
            legacy.localRecord = linked
            let legacyRow = PlaylistEntry(position: 0, addedAt: Date(timeIntervalSince1970: 500), playlist: playlist, track: legacy)
            legacyRow.record = blank
            legacyRow.recentPlayCount = 0
            context.insert(legacyRow)
            let legacyDuplicate = PlaylistEntry(position: 4, addedAt: Date(timeIntervalSince1970: 200), playlist: playlist, track: legacy)
            legacyDuplicate.record = blank
            context.insert(legacyDuplicate)
            let blankWithoutTrack = try canonical("blank-without-track", title: "", references: [], in: context)
            let placeholder = try entry(blankWithoutTrack, count: 4, position: 3, date: 300, playlist: playlist, in: context)
            try context.save()
            RecentPlaybackHistory.normalize(playlist, in: context)
            verify(playlist.entries.count == 3 && zero.isDeleted && legacyDuplicate.isDeleted)
            verify(legacyRow.recentPlayCount == 8, "Mixed legacy rows must migrate a shared Track's counter only once")
            verify(positive.recentPlayCount == 7, "A zero canonical counter must use the existing legacy migration, then add positive counts")
            verify(playlist.entries.contains { $0 === placeholder } && placeholder.recentPlayCount == 4,
                         "An empty-title record with no legacy Track remains a valid durable entry")
            verify(legacyRow.record === blank && legacyRow.track === legacy && legacy.playCount == 8)
            try context.save()
            RecentPlaybackHistory.normalize(playlist, in: context)
            verify(!context.hasChanges, "Positive counters plus a blank-title legacy row still use the fallback without rewriting")
        }
        let reopened = try container(url: url)
        let context = ModelContext(reopened)
        context.autosaveEnabled = false
        let playlist = try context.fetch(FetchDescriptor<Playlist>()).first!
        RecentPlaybackHistory.normalize(playlist, in: context)
        verify(playlist.orderedEntries.map(\.recentPlayCount) == [8, 7, 4] && !context.hasChanges)
        // Explicitly canonical-only empty metadata must also remain unchanged.
        let empty = Playlist(source: .mock, providerID: "empty-title", name: "空元数据", kind: .recentlyPlayed)
        let blank = try canonical("empty-only", title: "", references: [], in: context)
        _ = try entry(blank, count: 2, position: 0, date: 100, playlist: empty, in: context)
        try context.save()
        RecentPlaybackHistory.normalize(empty, in: context)
        verify(empty.entries.count == 1 && empty.entries[0].recentPlayCount == 2 && !context.hasChanges)
        // Every counter is already positive: only the blank-title/legacy guard
        // can prevent incorrectly grouping these rows by their shared blank record.
        let positiveLegacy = Playlist(source: .mock, providerID: "positive-legacy", name: "正计数旧记录", kind: .recentlyPlayed)
        let sharedBlank = try canonical("shared-blank", title: "", references: [], in: context)
        var retainedRows: [PlaylistEntry] = []
        var legacyTracks: [Track] = []
        var identities: [LocalTrackRecord] = []
        for index in 0..<2 {
            let identity = try canonical("positive-identity-\(index)", title: "Same legacy title",
                                         references: [reference(.netease, "positive-\(index)")], in: context)
            let legacyTrack = track("positive-\(index)", title: "Same legacy title")
            legacyTrack.localRecord = identity
            legacyTrack.playCount = 19
            let row = PlaylistEntry(position: index, addedAt: Date(timeIntervalSince1970: Double(600 - index)),
                                    playlist: positiveLegacy, track: legacyTrack)
            row.record = sharedBlank
            row.recentPlayCount = index + 2
            context.insert(row)
            retainedRows.append(row)
            legacyTracks.append(legacyTrack)
            identities.append(identity)
        }
        let canonicalDuplicate = try entry(identities[0], count: 4, position: 2, date: 400,
                                           playlist: positiveLegacy, in: context)
        try context.save()
        RecentPlaybackHistory.normalize(positiveLegacy, in: context)
        verify(positiveLegacy.orderedEntries.map(\.localID) == retainedRows.map(\.localID),
               "Positive-counter legacy rows use their resolved identities, not their shared blank record")
        verify(positiveLegacy.orderedEntries.map(\.recentPlayCount) == [6, 3] && canonicalDuplicate.isDeleted,
               "A mixed batch must merge a canonical row with its matching legacy identity through the fallback")
        verify(identities.allSatisfy { $0.playCount == 41 } && legacyTracks.allSatisfy { $0.playCount == 19 })
        let expectedPositiveIDs = retainedRows.map(\.localID)
        try context.save()
        let positiveReopened = try container(url: url)
        let positiveContext = ModelContext(positiveReopened)
        positiveContext.autosaveEnabled = false
        let positivePlaylist = try positiveContext.fetch(FetchDescriptor<Playlist>()).first { $0.providerID == "positive-legacy" }!
        RecentPlaybackHistory.normalize(positivePlaylist, in: positiveContext)
        verify(positivePlaylist.orderedEntries.map(\.localID) == expectedPositiveIDs
               && positivePlaylist.orderedEntries.map(\.recentPlayCount) == [6, 3] && !positiveContext.hasChanges)
        log("PASS: SQLite mixed legacy fallback, zero-counter migration, blank-title legacy precedence and canonical placeholders")
    }

    @MainActor static func seedCanonical(url: URL, count: Int) throws {
        let store = try container(url: url)
        let context = ModelContext(store)
        context.autosaveEnabled = false
        let playlist = Playlist(source: .mock, providerID: "canonical", name: "最近播放", kind: .recentlyPlayed)
        let artists = (0..<10).map { index in
            let artist = LocalArtistRecord(matchKey: "artist-\(index)")
            artist.name = "Artist \(index)"
            artist.providerReferencesData = try! JSONEncoder().encode([CatalogEntityID(source: .qq, kind: .artist, providerID: "artist-\(index)")])
            context.insert(artist)
            return artist
        }
        let albums = (0..<20).map { index in
            let album = LocalAlbumRecord(matchKey: "album-\(index)")
            album.title = "Album \(index)"
            album.artist = artists[index % artists.count]
            album.providerReferencesData = try! JSONEncoder().encode([CatalogEntityID(source: .qq, kind: .album, providerID: "album-\(index)")])
            context.insert(album)
            return album
        }
        for index in 0..<count {
            let record = try canonical("record-\(index)", title: "Song \(index)",
                                       references: [reference(.qq, "track-\(index)"), reference(.netease, "track-\(index)")], in: context)
            record.album = albums[index % albums.count]
            record.albumName = record.album!.title
            record.artists = [artists[index % artists.count]]
            record.artistNames = record.artists.map(\.name)
            _ = try entry(record, count: index % 7 + 1, position: index, date: Double(count - index),
                          reference: reference(.netease, "track-\(index)"), playlist: playlist, in: context)
        }
        try context.save()
    }

    @MainActor static func checkCanonicalLimit(url: URL) throws {
        try seedCanonical(url: url, count: 205)
        do {
            let store = try container(url: url)
            let context = ModelContext(store)
            context.autosaveEnabled = false
            let playlist = try context.fetch(FetchDescriptor<Playlist>()).first!
            RecentPlaybackHistory.normalize(playlist, in: context)
            verify(playlist.entries.count == 200 && playlist.orderedEntries.map(\.position) == Array(0..<200))
            verify(playlist.orderedEntries.first?.record?.title == "Song 0" && playlist.orderedEntries.last?.record?.title == "Song 199")
            let recordCount = try context.fetchCount(FetchDescriptor<LocalTrackRecord>())
            let projectionCount = try context.fetchCount(FetchDescriptor<Track>())
            verify(recordCount == 205, "Trimming removes memberships, never recordings")
            verify(projectionCount == 0, "Canonical cleanup must not persist disposable projections")
            try context.save()
        }
        let reopened = try container(url: url)
        let context = ModelContext(reopened)
        context.autosaveEnabled = false
        let playlist = try context.fetch(FetchDescriptor<Playlist>()).first!
        for _ in 0..<3 { RecentPlaybackHistory.normalize(playlist, in: context) }
        verify(playlist.entries.count == 200 && !context.hasChanges)
        log("PASS: SQLite 205 canonical memberships trim to newest 200 without deleting recordings; reopened normalization is read-only")
    }

    @MainActor static func checkCanonicalReadOnly(url: URL) throws {
        try seedCanonical(url: url, count: 200)
        let collectMetrics = ProcessInfo.processInfo.environment["RECENT_BENCHMARK"] == "1"
        var measurements: [[Double]] = []
        for _ in 0..<3 {
            // A new ModelContainer makes relationship/model faults cold. This
            // deliberately does not claim to flush the OS filesystem cache.
            let store = try container(url: url)
            let context = ModelContext(store)
            context.autosaveEnabled = false
            let playlist = try context.fetch(FetchDescriptor<Playlist>()).first!
            var times: [Double] = []
            for _ in 0..<3 {
                let start = collectMetrics ? ContinuousClock.now : nil
                RecentPlaybackHistory.normalize(playlist, in: context)
                if let start {
                    let elapsed = start.duration(to: .now).components
                    times.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
                }
                verify(!context.hasChanges, "No-change startup normalization must never dirty SQLite models")
            }
            verify(playlist.entries.count == 200 && playlist.orderedEntries.map(\.position) == Array(0..<200))
            verify(playlist.orderedEntries.map(\.recentPlayCount) == (0..<200).map { $0 % 7 + 1 })
            let trackCount = try context.fetchCount(FetchDescriptor<Track>())
            let albumCount = try context.fetchCount(FetchDescriptor<Album>())
            let artistCount = try context.fetchCount(FetchDescriptor<Artist>())
            verify(trackCount == 0 && albumCount == 0 && artistCount == 0)
            measurements.append(times)
        }
        if collectMetrics {
            let report: [String: Any] = [
                "label": ProcessInfo.processInfo.environment["RECENT_BENCH_LABEL"] ?? "current",
                "rows": 200, "albums": 20, "artists": 10,
                "model_container_cold_then_two_warm_ms": measurements,
                "three_startup_calls_total_ms": measurements.map { $0.reduce(0, +) }
            ]
            let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
            log("BENCH_RECENT " + String(decoding: json, as: UTF8.self))
        }
        log("PASS: 200 canonical SQLite rows, 3 fresh containers × 3 startup normalizations; no dirty state or persisted projection models")
    }

    static func checkLayout() {
        typealias Layout = RecentlyPlayedArtworkLayout
        func make(_ counts: [Int]) -> Layout {
            Layout.make(from: counts.enumerated().map { index, count in
                Layout.Artwork(id: "\(index)", title: "Album \(index)", url: "https://example.com/\(index).jpg",
                               playCount: count, lastPlayedAt: Date(timeIntervalSince1970: Double(-index)))
            })
        }
        verify(make([]).tiles.isEmpty)
        verify(make([10]).gridSize == 1)
        verify(make([100, 1, 1, 1, 1, 1]).tiles.count == 1, "Tiny shares are omitted")
        verify(make([1, 1, 1, 1]).gridSize == 2)
        let weighted = make([4, 1, 1, 1, 1, 1])
        verify(weighted.gridSize == 3 && weighted.tiles.map(\.side) == [2, 1, 1, 1, 1, 1])
        verify(make(Array(repeating: 1, count: 9)).tiles.count == 9)
        for counts in [[1, 1], [1, 1, 1], [8, 4, 2, 1, 1], [7, 3, 3, 2, 2, 1], Array(repeating: 1, count: 200)] {
            let layout = make(counts)
            var cells = Set<Int>()
            for tile in layout.tiles {
                verify(tile.side > 0 && tile.column + tile.side <= layout.gridSize && tile.row + tile.side <= layout.gridSize)
                for row in tile.row..<(tile.row + tile.side) {
                    for column in tile.column..<(tile.column + tile.side) {
                        verify(cells.insert(row * layout.gridSize + column).inserted, "Tiles must not overlap")
                    }
                }
            }
            verify(cells.count == layout.gridSize * layout.gridSize, "No holes in the cover")
            verify(Set(layout.tiles.map(\.id)).count == layout.tiles.count && layout.tiles.count <= 9)
            verify(make(counts) == layout, "Layout is deterministic")
        }
    }
}
