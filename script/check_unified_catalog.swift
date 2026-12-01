import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

nonisolated enum LibraryCollectionStore { enum CollectionError: Error { case missingTrack } }

// Route fixture exposes only the destinations used by the production related model.
enum Route { case artist(UUID), catalogArtist(MusicArtistSnapshot) }

@main struct UnifiedCatalogProbe {
    static func song(_ source: CatalogSource, _ id: String, title: String = "刀马旦", artists: [String] = ["周杰伦", "李玟"], album: String = "Promise", duration: Double = 192) -> MusicTrackSnapshot {
        let credits = artists.map { MusicArtistSnapshot(source: source, providerID: "\(source.rawValue)-\(UnifiedCatalogIdentity.normalized($0))", name: $0) }
        return MusicTrackSnapshot(source: source, catalogID: id, playbackID: "play-\(id)", providerType: source == .qq ? 1 : nil, title: title,
                                  artists: artists, album: album, pictureID: nil, lyricID: id, duration: duration, artistSnapshots: credits,
                                  albumSnapshot: MusicAlbumSnapshot(source: source, providerID: "album-\(id)", title: album, artists: credits))
    }
    @MainActor static func main() async throws {
        try await ArtistCollaborationProbe.check()
        try checkArtistPresentationAndRouting()
        try checkPureCollaborationSeeds()
        try await checkMissingDurationAndLegacyRecords()
        let netease = song(.netease, "1")
        let compilation = song(.netease, "2", artists: ["李玟", "周杰倫"], album: "男女情歌对唱冠军全记录", duration: 193)
        let qq = song(.qq, "3", artists: ["李玟", "周杰伦"])
        let live = song(.qq, "4", title: "刀马旦 (Live)")
        let remix = song(.qq, "5", title: "刀马旦 (Remix)")
        let cover = song(.qq, "6", artists: ["另一位艺人"])
        let unknownDuration = song(.joox, "7", duration: 0)
        let longVersion = song(.joox, "8", duration: 220)
        let merged = UnifiedCatalogIdentity.tracks([netease, compilation, qq, live, remix, cover, unknownDuration, longVersion])
        precondition(merged.count == 6, "One recording across compilations/sources; versions and covers stay distinct")
        precondition(merged[0].providerReferences.count == 3)
        precondition(merged[0].source == .qq && merged[0].albumSnapshot?.source == .qq)
        precondition(Set(merged[0].providerReferences.map(\.searchID)) == [netease.id, compilation.id, qq.id])
        let coco = song(.qq, "alias", artists: ["CoCo李玟", "周杰伦"], duration: 191)
        let aliasMatch = UnifiedCatalogIdentity.tracks([netease, coco])
        precondition(aliasMatch.count == 1 && aliasMatch[0].providerReferences.count == 2)
        precondition(UnifiedCatalogIdentity.tracks([netease, song(.qq, "ambiguous-alias", artists: ["CoCo李玟", "周杰伦"], album: "Unrelated")]).count == 2,
                     "A Latin prefix alone must not establish an alias without the same album")
        let artists = UnifiedCatalogIdentity.artists(netease.artistSnapshots + qq.artistSnapshots, recordings: merged)
        precondition(artists.count == 2 && artists.allSatisfy { $0.providerIDs.count == 2 })
        precondition(artists.allSatisfy { $0.source == .qq }, "Artist metadata follows source priority without losing mappings")
        let ambiguous = MusicArtistSnapshot(source: .joox, providerID: "unrelated", name: "周杰伦")
        precondition(UnifiedCatalogIdentity.artists(artists + [ambiguous], recordings: merged).count == 3,
                     "An equal artist name without recording evidence must not merge")
        let album = qq.albumSnapshot!
        let albumIDs = [netease.albumSnapshot!.id, album.id]
        let albumMappings = Dictionary(uniqueKeysWithValues: albumIDs.map { (UnifiedCatalogIdentity.key($0), "saved-album") })
        let linkedAlbums = UnifiedCatalogIdentity.albums([netease.albumSnapshot!, album], knownIdentities: albumMappings)
        precondition(linkedAlbums.count == 1 && linkedAlbums[0].id == album.id && Set(linkedAlbums[0].providerIDs) == Set(albumIDs))
        precondition(UnifiedCatalogIdentity.albums([netease.albumSnapshot!, album]).count == 2,
                     "Priority alone must not create an album association")
        let decoded = try JSONDecoder().decode(MusicAlbumSnapshot.self, from: JSONEncoder().encode(album))
        precondition(decoded.id.source == .qq && decoded.providerID == album.providerID,
                     "Album navigation/history must retain its source and provider ID")
        let roundTrip = try JSONDecoder().decode(MusicTrackSnapshot.self, from: JSONEncoder().encode(merged[0]))
        precondition(roundTrip.providerReferences == merged[0].providerReferences)
        var legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(netease)) as! [String: Any]
        legacyJSON.removeValue(forKey: "alternateProviders")
        let legacy = try JSONDecoder().decode(MusicTrackSnapshot.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
        precondition(legacy.providerReferences.count == 1)

        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        let queue = (0..<300).map { CatalogSearchImporter.transientTrack(from: song(.qq, "q\($0)")) }
        precondition(queue.count == 300 && queue.allSatisfy { $0.modelContext == nil })
        let before = try context.fetchCount(FetchDescriptor<Track>())
        precondition(before == 0, "Unplayed queue entries must not be saved")
        let selected = try CatalogSearchImporter.materialize(CatalogSearchImporter.transientTrack(from: merged[0]), in: context)
        try context.save()
        let after = try context.fetchCount(FetchDescriptor<Track>())
        precondition(after == 0, "Provider models remain transient; only the local entity is persisted")
        let references = try JSONDecoder().decode([CatalogTrackReference].self, from: selected.identityRecord!.providerReferencesData!)
        precondition(references.count == 3, "Persist one entity with all endpoint IDs, not three full tracks")
        let selectedNetease = try CatalogSearchImporter.track(from: netease, in: context)
        precondition(selectedNetease.identityRecord === selected.identityRecord, "Future provider loads reuse the stable identity")
        precondition(selectedNetease.artists.allSatisfy { artist in
            selected.artists.contains { $0.identityRecord === artist.identityRecord }
        }, "Artist endpoints linked by a shared recording must reuse their local identity")
        let artistIDs = try JSONDecoder().decode([CatalogEntityID].self, from: selected.artists[0].identityRecord!.providerReferencesData!)
        precondition(artistIDs.count == 2, "Store alternate artist IDs without importing their models")
        let invalid = MusicTrackSnapshot(source: .qq, catalogID: "bad", playbackID: "bad", title: "bad", artists: ["周杰伦"], album: "wrong", pictureID: nil, lyricID: nil, duration: 10, albumSnapshot: netease.albumSnapshot)
        do {
            _ = try CatalogSearchImporter.track(from: invalid, in: context)
            preconditionFailure("Mismatched provider IDs must never be rebound to another source")
        } catch CatalogSearchImporter.ImportError.mismatchedSource {}
        let start = Date.now
        let many = (0..<200).flatMap { i in [song(.qq, "a\(i)", title: "Song \(i)"), song(.netease, "b\(i)", title: "Song \(i)")] }
        precondition(UnifiedCatalogIdentity.tracks(many).count == 200)
        print("PASS: source IDs, deduplication, recording versions, evidence-based artist identity, reference persistence, lazy 300-song queue; 400-result merge \(Date.now.timeIntervalSince(start))s")
    }

    @MainActor static func checkArtistPresentationAndRouting() throws {
        precondition(MusicDisplayText.simplified("陳奕迅 / 周杰倫 / 張學友") == "陈奕迅 / 周杰伦 / 张学友")
        precondition(MusicDisplayText.simplified("Taylor Swift / Beyoncé (Live)") == "Taylor Swift / Beyoncé (Live)")
        precondition(MusicDisplayText.matches("陳奕迅", query: "陈奕迅"))
        let traditional = MusicArtistSnapshot(source: .qq, providerID: "raw-ID-倫", name: "周杰倫")
        let decoded = try JSONDecoder().decode(MusicArtistSnapshot.self, from: JSONEncoder().encode(traditional))
        precondition(decoded.name == "周杰倫" && decoded.displayName == "周杰伦" && decoded.providerID == "raw-ID-倫",
                     "Presentation applies to old decoded snapshots without mutating provider data")
        let fallback = MusicArtistSnapshot(source: .qq, providerID: "display:周杰伦", name: "周杰伦")
        let legacy = MusicArtistSnapshot(source: .qq, providerID: "search-track:one:artist:0", name: "周杰倫")
        let blank = MusicArtistSnapshot(source: .qq, providerID: "  ", name: "周杰倫")
        precondition(!fallback.hasProviderIdentity && !legacy.hasProviderIdentity && !blank.hasProviderIdentity)
        precondition(fallback.matches(traditional) && legacy.matches(traditional) && traditional.hasProviderIdentity)
        precondition(!traditional.matches(MusicArtistSnapshot(source: .qq, providerID: "another-person", name: "周杰伦")),
                     "Different real IDs must not merge because of equal display names")
        precondition(!fallback.matches(MusicArtistSnapshot(source: .joox, providerID: "display:周杰倫", name: "周杰倫")))

        let qq = song(.qq, "artist-qq", artists: ["周杰倫", "李玟"])
        let netease = song(.netease, "artist-netease", artists: ["李玟", "周杰伦"])
        let related = RelatedArtistItem.catalogArtists(in: [qq, netease])
        precondition(related.count == 2 && related.allSatisfy { $0.appearanceCount == 1 },
                     "Related counts count unified recordings, not provider duplicates")
        let jay = related.first { $0.name == "周杰伦" }!
        guard case .catalogArtist(let destination) = jay.route else { preconditionFailure("Expected catalogue route") }
        precondition(destination.id == qq.artistSnapshots[0].id && destination.providerIDs.count == 2)
        let collaborators = RelatedArtistItem.catalogCollaborators(in: [qq, netease], excluding: netease.artistSnapshots[1])
        precondition(collaborators.count == 1 && collaborators[0].name == "李玟",
                     "Exclude the artist through alternate provider IDs too")

        let fallbackTracks = ["周杰倫", "周杰伦"].enumerated().map { index, name in
            MusicTrackSnapshot(source: .qq, catalogID: "fallback-\(index)", playbackID: "fallback-\(index)",
                               title: "Song \(index)", artists: [name], album: "Album", pictureID: nil, lyricID: nil, duration: 200)
        }
        let fallbackItems = RelatedArtistItem.catalogArtists(in: fallbackTracks)
        precondition(fallbackItems.count == 1 && fallbackItems[0].name == "周杰伦" && fallbackItems[0].appearanceCount == 2)

        let localArtist = Artist(source: .qq, providerID: traditional.providerID, name: traditional.name)
        let localTrack = Track(source: .qq, providerID: "local", playbackID: "local", name: "夜曲", artistNames: [traditional.name], duration: 226)
        localTrack.artists = [localArtist]
        let localItems = RelatedArtistItem.localArtists(in: [localTrack])
        guard case .catalogArtist(let localDestination) = localItems[0].route else {
            preconditionFailure("Imported artists must navigate to their full provider catalogue")
        }
        precondition(localItems[0].name == "周杰伦" && localDestination.id == traditional.id && localArtist.name == "周杰倫")
        localArtist.providerID = "search-track:local:artist:0"
        let placeholder = RelatedArtistItem.localArtists(in: [localTrack])[0]
        guard case .catalogArtist(let placeholderDestination) = placeholder.route else { preconditionFailure() }
        precondition(placeholderDestination.providerID.hasPrefix("display:") && !placeholderDestination.hasProviderIdentity)
        precondition(placeholderDestination.matches(traditional), "Legacy placeholder routes use normalized name search, never fake native endpoints")
        localArtist.source = .mock
        guard case .artist(let localID) = RelatedArtistItem.localArtists(in: [localTrack])[0].route else { preconditionFailure() }
        precondition(localID == localArtist.localID)
        print("PASS: shared simplified metadata, raw ID preservation, related artist grouping, native/fallback/local routing")
    }

    @MainActor static func checkMissingDurationAndLegacyRecords() async throws {
        let qq = song(.qq, "nocturne-qq", title: "夜曲", artists: ["周杰伦"], album: "十一月的萧邦", duration: 226)
        let joox = song(.joox, "nocturne-joox", title: "夜曲", artists: ["周杰倫"], album: "十一月的蕭邦", duration: 0)
        for values in [[qq, joox], [joox, qq]] {
            let merged = UnifiedCatalogIdentity.tracks(values)
            precondition(merged.count == 1 && merged[0].providerReferences.count == 2)
            precondition(merged[0].displayDuration == 226 && merged[0].source == .qq,
                         "Source priority must not depend on input order")
            let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let context = ModelContext(container)
            let first = try CatalogSearchImporter.track(from: values[0], in: context)
            let second = try CatalogSearchImporter.track(from: values[1], in: context)
            precondition(first.identityRecord === second.identityRecord && first.displayDuration == 226 && second.displayDuration == 226)
        }
        let conflicting = song(.netease, "different", title: "夜曲", artists: ["周杰伦"], album: "十一月的萧邦", duration: 250)
        for values in [[joox, qq, conflicting], [qq, conflicting, joox], [conflicting, joox, qq]] {
            precondition(UnifiedCatalogIdentity.tracks(values).count == 3, "Missing duration cannot bridge conflicting recordings")
        }
        for (title, album) in [("夜曲 (Live)", "十一月的萧邦"), ("夜曲 (Remix)", "十一月的萧邦"), ("夜曲", ""), ("夜曲", "另一张专辑")] {
            let uncertain = song(.joox, "uncertain", title: title, artists: ["周杰伦"], album: album, duration: 0)
            precondition(UnifiedCatalogIdentity.tracks([qq, uncertain]).count == 2)
        }

        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        func legacy(_ snapshot: MusicTrackSnapshot, count: Int) -> Track {
            let artist = Artist(source: snapshot.source, providerID: snapshot.artistSnapshots[0].providerID, name: snapshot.artists[0])
            let album = Album(source: snapshot.source, providerID: snapshot.albumSnapshot!.providerID, name: snapshot.album, artist: artist)
            let oldArtist = LocalArtistRecord(matchKey: "old-artist:\(snapshot.id)")
            let oldAlbum = LocalAlbumRecord(matchKey: "old-album:\(snapshot.id)")
            context.insert(oldArtist)
            context.insert(oldAlbum)
            artist.localRecord = oldArtist
            album.localRecord = oldAlbum
            let track = Track(source: snapshot.source, providerID: snapshot.catalogID, playbackID: snapshot.playbackID,
                              name: snapshot.title, artistNames: snapshot.artists, albumID: album.providerID,
                              albumName: snapshot.album, duration: snapshot.duration, album: album, artists: [artist])
            let oldRecord = LocalTrackRecord(matchKey: "old-source-key:\(snapshot.id)")
            context.insert(oldRecord)
            track.localRecord = oldRecord
            track.playCount = count
            context.insert(track)
            return track
        }
        let oldQQ = legacy(qq, count: 3), oldJoox = legacy(joox, count: 2)
        oldJoox.album!.identityRecord!.isFavorite = true
        oldJoox.artists[0].identityRecord!.isFavorite = true
        let favorites = Playlist(source: .mock, providerID: "favorites", name: "我喜欢", kind: .favorites)
        let saved = Playlist(source: .mock, providerID: "saved", name: "Saved")
        let recent = Playlist(source: .mock, providerID: "recent", name: "最近播放", kind: .recentlyPlayed)
        context.insert(PlaylistEntry(position: 0, playlist: favorites, track: oldJoox))
        context.insert(PlaylistEntry(position: 0, playlist: saved, track: oldQQ))
        for (index, track) in [oldQQ, oldJoox].enumerated() {
            let entry = PlaylistEntry(position: index, lastPlayedAt: Date(timeIntervalSince1970: Double(index)), playlist: recent, track: track)
            entry.recentPlayCount = track.playCount
            context.insert(entry)
        }
        let oldIDs = [oldQQ.identityRecord!.localID, oldJoox.identityRecord!.localID]
        try context.save()
        try LocalLibraryIdentityStore.reconcile(in: context)
        precondition(oldQQ.identityRecord === oldJoox.identityRecord && oldIDs.contains(oldQQ.identityRecord!.localID))
        precondition(oldQQ.isFavorite && oldJoox.isFavorite && oldQQ.libraryPlayCount == 5)
        precondition(oldJoox.duration == 0 && oldJoox.displayDuration == 226, "Presentation fills missing metadata without rewriting the provider payload")
        precondition(oldQQ.album?.identityRecord === oldJoox.album?.identityRecord)
        precondition(oldQQ.artists[0].identityRecord === oldJoox.artists[0].identityRecord)
        precondition(oldQQ.album!.identityRecord!.isFavorite && oldQQ.artists[0].identityRecord!.isFavorite)
        try LocalEntityStore.migrate(in: context)
        try context.save()
        try await LibraryReadStore.reload(in: context)
        guard let library = await PlaylistLibraryCache().snapshot(context: context) else { throw CancellationError() }
        precondition(library.tracks.count == 1 && library.albums[0].fullAlbums.count == 2)
        precondition(Set(oldJoox.recordingSources) == [.qq, .joox])
        let references = try JSONDecoder().decode([CatalogTrackReference].self, from: oldQQ.identityRecord!.providerReferencesData!)
        precondition(Set(references.map(\.searchID)) == [qq.id, joox.id])
        RecentPlaybackHistory.normalize(recent, in: context)
        precondition(recent.entries.count == 1 && recent.entries[0].track === oldJoox && recent.entries[0].recentPlayCount == 5)
        let recordID = oldQQ.identityRecord!.localID
        try LocalLibraryIdentityStore.reconcile(in: context)
        precondition(oldQQ.identityRecord!.localID == recordID && oldJoox.identityRecord!.localID == recordID)
        let remainingRecords = try context.fetchCount(FetchDescriptor<LocalTrackRecord>())
        precondition(remainingRecords == 1, "Legacy source-specific records are consolidated, not merely hidden")
        precondition(oldQQ.playCount == 3 && oldJoox.playCount == 2 && favorites.entries.count == 1)
        oldQQ.album!.identityRecord!.isFavorite = false
        oldQQ.artists[0].identityRecord!.isFavorite = false
        try context.save()
        let albumRecords = try context.fetch(FetchDescriptor<LocalAlbumRecord>())
        let artistRecords = try context.fetch(FetchDescriptor<LocalArtistRecord>())
        precondition(albumRecords.count == 1 && artistRecords.count == 1)
        precondition(!albumRecords[0].isFavorite && !artistRecords[0].isFavorite, "Obsolete identities must not leave stale favorites")
        print("PASS: QQ/Joox 夜曲, absent duration, simplified/traditional metadata, both import orders, ambiguous versions, legacy identity merge, favorites/counts/history and provider routes")
    }
}

extension UnifiedCatalogProbe {
    @MainActor static func checkPureCollaborationSeeds() throws {
        let artist = LocalArtistRecord(matchKey: "pure-seed-artist")
        artist.name = "周杰倫"
        artist.providerReferencesData = try JSONEncoder().encode([
            CatalogEntityID(source: .qq, kind: .artist, providerID: "jay-qq"),
            CatalogEntityID(source: .netease, kind: .artist, providerID: "jay-ne")])
        let record = LocalTrackRecord(matchKey: "pure-seed-record")
        record.title = "夜曲"; record.artistNames = ["周杰倫"]; record.albumName = "十一月的蕭邦"
        record.artists = [artist]; record.duration = 226
        record.providerReferencesData = try JSONEncoder().encode([
            CatalogTrackReference(id: .init(source: .netease, kind: .track, providerID: "ne"), playbackID: "ne-play", providerType: nil, lyricID: "ne-lyric", duration: 226),
            CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: "qq"), playbackID: "qq-play", providerType: 1, lyricID: "qq-lyric", duration: 226)])
        let album = LocalAlbumRecord(matchKey: "pure-seed-album"); album.title = record.albumName
        album.providerReferencesData = try JSONEncoder().encode([CatalogEntityID(source: .qq, kind: .album, providerID: "album-qq")])
        record.album = album
        let emptyRecord = LocalTrackRecord(matchKey: "pure-seed-empty")
        let read = LibraryReadSnapshot(tracks: [LibraryTrackValue(record), LibraryTrackValue(emptyRecord)],
            albums: [LibraryAlbumValue(album)], artists: [LibraryArtistValue(artist)])
        let canonical = read.displayTrack(id: record.localID)!
        let legacy = Track(source: .qq, providerID: "legacy", playbackID: "legacy-play", name: "Legacy", artistNames: [], duration: 100)
        legacy.artists = [read.displayArtist(id: artist.localID)!]
        let empty = read.displayTrack(id: emptyRecord.localID)!
        precondition([canonical, legacy, empty].allSatisfy { $0.entityRecord == nil && $0.localRecord == nil && $0.modelContext == nil })
        var capture = LocalRelatedArtistCapture()
        let inputs = [canonical, legacy, empty].map { track -> LocalRelatedTrackSeed in
            capture.append(track)
            return .init(track, artistIDs: capture.artistIDs(track.artists))
        }
        let snapshots = capture.input.artists.mapValues { $0.snapshot() }
        for (track, input) in zip([canonical, legacy, empty], inputs) {
            var expected = UnifiedRecordingStore.snapshot(track)
            expected.artistSnapshots = track.artists.map { RelatedArtistItem.snapshot($0) }
            let actual = input.resolve(artists: input.artistIDs.compactMap { snapshots[$0] })
            precondition(actual == expected, "Pure seed decode preserves the exact production snapshot and provider semantics")
        }
        precondition(capture.input.artists.count == 1, "Shared artist metadata is captured once across canonical and legacy rows")
        let firstArtist = Artist(localID: artist.localID, source: .mock, providerID: "first-projection", name: "First in capture")
        let secondArtist = Artist(localID: artist.localID, source: .mock, providerID: "second-projection", name: "First in playlist")
        firstArtist.displayValue = LibraryArtistValue(artist); secondArtist.displayValue = LibraryArtistValue(artist)
        let firstTrack = Track(source: .mock, providerID: "first", playbackID: "first-play", name: "First", duration: 1)
        let secondTrack = Track(source: .mock, providerID: "second", playbackID: "second-play", name: "Second", duration: 1)
        firstTrack.artists = [firstArtist]; secondTrack.artists = [secondArtist]
        var legacyCapture = LocalRelatedArtistCapture()
        legacyCapture.append(firstTrack); legacyCapture.append(secondTrack)
        let reordered = legacyCapture.input.resolve(order: [1, 0])
        precondition(reordered.count == 1 && reordered[0].appearanceCount == 2)
        precondition(reordered[0].artist.name == secondArtist.name && reordered[0].localArtistID == secondArtist.localID,
                     "Distinct value projections sharing one canonical identity preserve the first playlist-order representative and local route")
        print("PASS: pure collaboration seed decode equals canonical/catalog/empty snapshots, provider aliases and playlist-order value representatives")
    }
}
