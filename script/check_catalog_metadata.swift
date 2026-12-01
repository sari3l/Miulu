import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

@main struct CatalogMetadataProbe {
    @MainActor static func check(_ value: Bool, _ message: String = "Check failed", line: UInt = #line) {
        if !value { FileHandle.standardError.write(Data("FAIL line \(line): \(message)\n".utf8)) }
        Swift.precondition(value, message)
    }

    @MainActor static func main() async throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let favorite = Playlist(source: .mock, providerID: "favorite", name: "Favorites", kind: .favorites)
        let remoteFavorite = Playlist(source: .qq, providerID: "account-favorite", name: "Remote Favorites", kind: .favorites, ownership: .account)
        let recent = Playlist(source: .mock, providerID: "recent", name: "Recent", kind: .recentlyPlayed)
        let members = Playlist(source: .mock, providerID: "members", name: "1000 members", isEditable: true)
        for playlist in [favorite, remoteFavorite, recent, members] { context.insert(playlist) }
        var tracks: [LocalTrackRecord] = [], artists: [LocalArtistRecord] = []
        for number in 0..<1000 {
            let record = LocalTrackRecord(matchKey: String(format: "track-%04d", number))
            record.title = "Song \(number)"
            record.providerReferencesData = try JSONEncoder().encode([reference("primary-\(number)"), reference("alias-\(number)", source: .netease)])
            context.insert(record); tracks.append(record)
            add(record, to: members, in: context)
            if number.isMultiple(of: 5) { add(record, to: favorite, in: context) }
            if number.isMultiple(of: 7) { add(record, to: remoteFavorite, in: context) }
        }
        for number in 0..<30 {
            let artist = LocalArtistRecord(matchKey: "artist-\(number)")
            artist.name = "Artist \(number)"; artist.isFavorite = number.isMultiple(of: 3)
            artist.providerReferencesData = try JSONEncoder().encode([CatalogEntityID(source: .qq, kind: .artist, providerID: "artist-\(number)")])
            context.insert(artist); artists.append(artist)
            let album = LocalAlbumRecord(matchKey: "album-\(number)")
            album.title = "Album \(number)"; album.isFavorite = number.isMultiple(of: 4)
            album.providerReferencesData = try JSONEncoder().encode([CatalogEntityID(source: .netease, kind: .album, providerID: "album-\(number)")])
            context.insert(album)
        }
        let variant = Track(source: .qq, providerID: "legacy-catalog", playbackID: "legacy-playback", name: "Legacy", duration: 30)
        variant.localRecord = tracks[999]
        tracks[999].providerReferencesData = try JSONEncoder().encode([reference("legacy-playback")])
        context.insert(variant)
        add(tracks[999], to: favorite, in: context)
        try await publish(context)

        let expected = try originalSnapshot(in: context)
        let presentation = CatalogLibraryMetadataPresentation()
        try await load(presentation, context: context)
        check(presentation.value.identities == expected.identities && presentation.value.favorites == expected.favorites
                     && presentation.buildCount == 1)
        check(presentation.value.favorites.contains("qq:track:legacy-playback"))
        check(!presentation.value.favorites.contains("qq:track:primary-7"), "Remote favorites do not set local favorite state")
        for _ in 0..<100 { _ = presentation.key(in: context); try await load(presentation, context: context) }
        check(presentation.buildCount == 1)
        try await checkMembership(presentation, context: context, playlist: members, tracks: tracks)

        let oldKey = presentation.key(in: context)
        tracks[0].providerReferencesData = try JSONEncoder().encode([reference("changed-alias")])
        await presentation.load(in: context)
        check(presentation.key(in: context) == oldKey && presentation.value.identities["qq:track:primary-0"] != nil, "Unpublished edits do not change DTO metadata")
        try await load(presentation, context: context)
        check(presentation.value.identities["qq:track:primary-0"] == nil)
        check(presentation.value.identities["qq:track:changed-alias"] == tracks[0].localID.uuidString)
        check(presentation.value.favorites.contains("qq:track:changed-alias"))
        artists[0].isFavorite = false
        try await load(presentation, context: context)
        check(!presentation.value.favorites.contains("qq:artist:artist-0"))
        variant.playbackID = "legacy-renamed"
        tracks[999].providerReferencesData = try JSONEncoder().encode([reference("legacy-renamed")])
        try await load(presentation, context: context)
        check(presentation.value.identities["qq:track:legacy-playback"] == nil)
        check(presentation.value.identities["qq:track:legacy-renamed"] == tracks[999].localID.uuidString)
        try await publish(context)
        try await load(presentation, context: context)
        let buildCount = presentation.buildCount
        tracks[10].playCount += 1
        add(tracks[10], to: recent, in: context)
        try await publish(context)
        try await load(presentation, context: context)
        check(presentation.buildCount == buildCount + 1, "A new read revision rebuilds metadata even when only playback data changed")

        let entry = favorite.entries.first { $0.record === tracks[5] }!
        context.delete(entry); add(tracks[6], to: favorite, in: context)
        try await publish(context)
        try await load(presentation, context: context)
        check(!presentation.value.favorites.contains("qq:track:primary-5"))
        check(presentation.value.favorites.contains("qq:track:primary-6"))
        favorite.ownership = .account
        try await load(presentation, context: context)
        check(!presentation.value.favorites.contains("qq:track:primary-6"), "Same-count ownership changes invalidate favorites")
        favorite.ownership = .local
        try await load(presentation, context: context)
        check(presentation.value.favorites.contains("qq:track:primary-6"))
        try await publish(context)

        let newRecord = LocalTrackRecord(matchKey: "replacement")
        newRecord.title = "Replacement"
        newRecord.providerReferencesData = try JSONEncoder().encode([reference("replacement")])
        context.delete(tracks[998]); context.insert(newRecord)
        try await publish(context)
        try await load(presentation, context: context)
        check(presentation.value.identities["qq:track:primary-998"] == nil)
        check(presentation.value.identities["qq:track:replacement"] == newRecord.localID.uuidString)
        let afterEdits = try originalSnapshot(in: context)
        check(presentation.value.identities == afterEdits.identities && presentation.value.favorites == afterEdits.favorites)

        let cancelled = CatalogLibraryMetadataPresentation()
        let cancelledLoad = Task { @MainActor in await cancelled.load(in: context) }
        await Task.yield(); cancelledLoad.cancel(); await cancelledLoad.value
        check(cancelled.buildCount == 0 && cancelled.value.identities.isEmpty)
        await cancelled.load(in: context)
        check(cancelled.buildCount == 1 && cancelled.value == presentation.value)
        let changing = CatalogLibraryMetadataPresentation()
        var changingStarted = false
        let changingLoad = Task { @MainActor in changingStarted = true; await changing.load(in: context) }
        while !changingStarted { await Task.yield() }
        changing.invalidateAfterExternalCommit()
        tracks[1].providerReferencesData = try JSONEncoder().encode([reference("during-build")])
        try await publish(context); await changingLoad.value
        check(changing.buildCount == 0)
        await changing.load(in: context)
        check(changing.value.identities["qq:track:during-build"] != nil)
        let other = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let otherContext = ModelContext(other)
        let switching = CatalogLibraryMetadataPresentation()
        let oldLoad = Task { @MainActor in await switching.load(in: context) }
        await Task.yield(); await switching.load(in: otherContext); await oldLoad.value
        check(switching.value.identities.isEmpty && switching.buildCount == 1)
        var warmRaceStarted = false
        let warmRace = Task { @MainActor in
            warmRaceStarted = true
            await switching.load(in: context)
        }
        while !warmRaceStarted { await Task.yield() }
        await switching.load(in: otherContext)
        await warmRace.value
        check(switching.value.identities.isEmpty, "A cached context request revokes a different pending context")
        let unknownBuild = changing.buildCount
        NotificationCenter.default.post(name: ModelContext.didSave, object: context)
        await changing.load(in: context)
        check(changing.buildCount == unknownBuild, "Save notifications alone do not replace the published DTO revision")
        changing.invalidateAfterExternalCommit()
        await changing.load(in: context)
        check(changing.buildCount == unknownBuild + 1, "Explicit external-commit invalidation remains retryable")
        try await checkPlaylistSearchInvalidation()
        for count in [1000, 5000] { try await checkPlaylistSearchScale(count: count) }
        print("PASS: 1000-record metadata/membership equivalence, local aliases, migrated legacy source identity, account exact endpoints and fallback, malformed fallback, local-only favorites, warm reuse, same-count alias/ownership/playlist/record/provider-reference/membership/replacement edits, published playback revision refresh, cancellation/retry, save-during-build, context isolation and unknown-save handling")
    }

    @MainActor static func publish(_ context: ModelContext) async throws {
        try context.save()
        try await LibraryReadStore.reload(in: context)
    }

    @MainActor static func load(_ presentation: CatalogLibraryMetadataPresentation, context: ModelContext) async throws {
        if context.hasChanges { try await publish(context) }
        await presentation.load(in: context)
    }

    static func reference(_ id: String, source: CatalogSource = .qq) -> CatalogTrackReference {
        CatalogTrackReference(id: .init(source: source, kind: .track, providerID: id), playbackID: id,
                              providerType: nil, lyricID: nil, duration: 30)
    }

    static func result(_ id: String, source: CatalogSource = .qq) -> MusicTrackSnapshot {
        MusicTrackSnapshot(source: source, catalogID: id, playbackID: id, title: id, artists: [],
                           album: "", pictureID: nil, lyricID: nil, duration: 30)
    }

    @MainActor static func originalContains(_ result: MusicTrackSnapshot, in playlist: Playlist, metadata: CatalogLibraryMetadata) -> Bool {
        let recordingIDs = Set(result.providerReferences.compactMap { metadata.identities[$0.searchID] })
        let sourceIdentity = "\(result.source.rawValue):\(result.playbackID)"
        return playlist.entries.contains { entry in
            if playlist.ownership == .local, let record = entry.record {
                return recordingIDs.contains(record.localID.uuidString)
            }
            return entry.resolvedSourceIdentity == sourceIdentity
        }
    }

    @MainActor static func checkMembership(_ presentation: CatalogLibraryMetadataPresentation, context: ModelContext,
                                         playlist: Playlist, tracks: [LocalTrackRecord]) async throws {
        func contains(_ result: MusicTrackSnapshot, _ playlist: Playlist) -> Bool {
            presentation.value.contains(result: result, playlistID: playlist.localID, ownership: playlist.ownership)
        }
        for number in 0..<999 {
            check(contains(result("primary-\(number)"), playlist))
            check(contains(result("alias-\(number)", source: .netease), playlist), "Local membership recognizes every provider alias")
        }
        check(contains(result("legacy-playback"), playlist), "Legacy provider metadata resolves a canonical member")
        check(!contains(result("absent"), playlist))
        let candidates = (0..<20).flatMap { [result("primary-\($0)"), result("alias-\($0)", source: .netease)] }
        let old = candidates.map { originalContains($0, in: playlist, metadata: presentation.value) }
        let indexed = candidates.map { contains($0, playlist) }
        check(old == indexed)

        let account = Playlist(source: .qq, providerID: "account", name: "Account", ownership: .account, isEditable: true)
        let legacy = Playlist(source: .mock, providerID: "legacy", name: "Legacy", isEditable: true)
        let destination = Playlist(source: .mock, providerID: "moved", name: "Moved", isEditable: true)
        for value in [account, legacy, destination] { context.insert(value) }
        let explicit = PlaylistEntry(position: 0, playlist: account)
        explicit.record = tracks[0]
        explicit.providerReferenceData = try JSONEncoder().encode(reference("alias-0", source: .netease))
        context.insert(explicit)
        add(tracks[1], to: account, in: context)
        let malformed = PlaylistEntry(position: 2, playlist: account)
        malformed.record = tracks[2]; malformed.providerReferenceData = Data("bad json".utf8)
        context.insert(malformed)
        add(tracks[999], to: account, in: context)
        let endpointlessRecord = LocalTrackRecord(matchKey: "endpointless-canonical")
        endpointlessRecord.title = "Endpointless"
        endpointlessRecord.providerReferencesData = Data("bad json".utf8)
        context.insert(endpointlessRecord)
        add(endpointlessRecord, to: account, in: context)
        let legacyTrack = Track(source: .joox, providerID: "legacy-catalog", playbackID: "legacy-raw", name: "Legacy source", duration: 30)
        let legacyRecord = LocalTrackRecord(matchKey: "migrated-legacy-source")
        legacyRecord.title = "Legacy source"
        legacyRecord.providerReferencesData = try JSONEncoder().encode([reference("legacy-raw", source: .joox)])
        context.insert(legacyRecord)
        legacyTrack.localRecord = legacyRecord
        context.insert(legacyTrack)
        let legacyEntry = PlaylistEntry(position: 0, playlist: legacy, track: legacyTrack)
        legacyEntry.record = legacyRecord
        context.insert(legacyEntry)
        let transitionalTrack = Track(source: .joox, providerID: "old-catalog", playbackID: "old-playback", name: "Unmigrated", duration: 30)
        context.insert(transitionalTrack)
        let transitionalRecord = LocalTrackRecord(matchKey: "migrated-transitional")
        transitionalRecord.title = "Unmigrated"
        transitionalRecord.providerReferencesData = try JSONEncoder().encode([reference("old-playback", source: .joox)])
        context.insert(transitionalRecord)
        let transitional = PlaylistEntry(position: 3, playlist: account, track: transitionalTrack)
        transitional.record = transitionalRecord
        transitional.providerReferenceData = nil
        context.insert(transitional)
        try await publish(context); try await load(presentation, context: context)
        check(contains(result("alias-0", source: .netease), account))
        check(!contains(result("primary-0"), account), "Account membership cannot substitute another recording endpoint")
        check(contains(result("primary-1"), account) && !contains(result("alias-1", source: .netease), account))
        check(contains(result("primary-2"), account), "Bad endpoint data falls back to the record's preferred source")
        check(contains(result("legacy-playback"), account), "Migrated canonical endpoints remain available to account membership")
        check(contains(result("", source: .mock), account), "Canonical rows without a usable endpoint retain the existing mock source fallback")
        check(contains(result("old-playback", source: .joox), account) && !contains(result("new-endpoint"), account))
        check(contains(result("legacy-raw", source: .joox), legacy))
        check(!contains(result("primary-4"), legacy), "Migrated legacy membership does not inherit a different canonical recording")
        var aliased = result("outside", source: .netease)
        aliased.alternateProviders = [reference("primary-1")]
        check(contains(aliased, playlist) && !contains(aliased, account))
        for candidate in candidates + [aliased, result("legacy-raw", source: .joox), result("old-playback", source: .joox), result("", source: .mock)] {
            for value in [playlist, account, legacy, destination] {
                check(contains(candidate, value) == originalContains(candidate, in: value, metadata: presentation.value))
            }
        }

        let moved = playlist.entries.first { $0.record === tracks[50] }!
        moved.playlist = destination
        try await load(presentation, context: context)
        check(!contains(result("primary-50"), playlist) && contains(result("primary-50"), destination))
        moved.record = tracks[51]
        try await load(presentation, context: context)
        check(!contains(result("primary-50"), destination) && contains(result("primary-51"), destination))
        explicit.providerReferenceData = try JSONEncoder().encode(reference("explicit-changed"))
        try await load(presentation, context: context)
        check(!contains(result("alias-0", source: .netease), account) && contains(result("explicit-changed"), account))
        transitionalRecord.title = "Now canonical"
        transitionalRecord.providerReferencesData = try JSONEncoder().encode([reference("new-endpoint")])
        try await load(presentation, context: context)
        check(!contains(result("old-playback", source: .joox), account) && contains(result("new-endpoint"), account))
        legacyTrack.playbackID = "legacy-updated"
        legacyRecord.providerReferencesData = try JSONEncoder().encode([reference("legacy-updated", source: .joox)])
        try await load(presentation, context: context)
        check(!contains(result("legacy-raw", source: .joox), legacy) && contains(result("legacy-updated", source: .joox), legacy))
        playlist.ownership = .account
        try await load(presentation, context: context)
        check(!contains(result("alias-1", source: .netease), playlist) && contains(result("primary-1"), playlist))
        playlist.ownership = .local
        let replaced = playlist.entries.first { $0.record === tracks[20] }!
        context.delete(replaced); add(tracks[21], to: playlist, in: context)
        try await publish(context); try await load(presentation, context: context)
        check(!contains(result("primary-20"), playlist) && contains(result("primary-21"), playlist), "Same-count membership replacement refreshes the index")
        context.delete(moved)
        try await publish(context); try await load(presentation, context: context)
        check(!contains(result("primary-51"), destination))
    }
    @MainActor static func add(_ record: LocalTrackRecord, to playlist: Playlist, in context: ModelContext) {
        let entry = PlaylistEntry(position: 0, playlist: playlist)
        entry.record = record; context.insert(entry)
    }
    @MainActor static func originalSnapshot(in context: ModelContext) throws -> CatalogLibraryMetadata {
        var rows: [PersistentMetadataRow] = []
        for record in try context.fetch(FetchDescriptor<LocalArtistRecord>()) {
            rows.append(.init(localID: record.localID.uuidString, references: record.providerReferencesData,
                isTrack: false, isFavorite: record.isFavorite, variantKeys: record.variants.map { "\($0.sourceRaw):artist:\($0.providerID)" }))
        }
        for record in try context.fetch(FetchDescriptor<LocalAlbumRecord>()) {
            rows.append(.init(localID: record.localID.uuidString, references: record.providerReferencesData,
                isTrack: false, isFavorite: record.isFavorite, variantKeys: record.variants.map { "\($0.sourceRaw):album:\($0.providerID)" }))
        }
        for record in try context.fetch(FetchDescriptor<LocalTrackRecord>()) {
            rows.append(.init(localID: record.localID.uuidString, references: record.providerReferencesData,
                isTrack: true, isFavorite: false, variantKeys: record.variants.map { "\($0.sourceRaw):track:\($0.playbackID)" }))
        }
        for entry in try context.fetch(FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.playlist?.kindRaw == "favorites" }))
            where entry.playlist?.ownership == .local {
            let record = entry.record ?? entry.track?.identityRecord
            var keys = record?.variants.map { "\($0.sourceRaw):track:\($0.playbackID)" } ?? []
            if let track = entry.track { keys.append("\(track.sourceRaw):track:\(track.playbackID)") }
            rows.append(.init(localID: nil, references: record?.providerReferencesData,
                isTrack: true, isFavorite: true, variantKeys: keys))
        }
        // Test-only copy of the previous persistent identity/favorite resolver.
        // Do not use the new DTO derivation as the equivalence oracle.
        var value = CatalogLibraryMetadata()
        let decoder = JSONDecoder()
        for row in rows {
            let decoded: [String]
            if row.isTrack {
                decoded = (row.references.flatMap { try? decoder.decode([CatalogTrackReference].self, from: $0) } ?? [])
                    .map { "\($0.id.source.rawValue):track:\($0.playbackID)" }
            } else {
                decoded = (row.references.flatMap { try? decoder.decode([CatalogEntityID].self, from: $0) } ?? [])
                    .map { "\($0.source.rawValue):\($0.kind.rawValue):\($0.providerID)" }
            }
            for key in decoded + row.variantKeys {
                if let id = row.localID { value.identities[key] = id }
                if row.isFavorite { value.favorites.insert(key) }
            }
        }
        return value
    }
}

extension CatalogMetadataProbe {
    @MainActor static func checkPlaylistSearchInvalidation() async throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let empty = Playlist(source: .mock, providerID: "empty", name: "Empty collection", descriptionText: "Quiet evenings")
        let playlist = Playlist(source: .mock, providerID: "search", name: "Collection")
        let recent = Playlist(source: .mock, providerID: "recent", name: "Hidden recent", kind: .recentlyPlayed)
        let favorites = Playlist(source: .mock, providerID: "favorites", name: "Empty favorites", kind: .favorites)
        [empty, playlist, recent, favorites].forEach { context.insert($0) }
        let record = LocalTrackRecord(matchKey: "search-text")
        record.title = "Canonical title"; record.artistNames = ["First", "Second"]; record.albumName = "Canonical album"
        context.insert(record)
        let legacy = Track(source: .qq, providerID: "legacy", playbackID: "legacy", name: "Legacy title", artistNames: ["Legacy artist"], albumName: "Legacy album", duration: 30)
        context.insert(legacy)
        let entry = PlaylistEntry(position: 0, playlist: playlist, track: legacy)
        entry.record = record; context.insert(entry)
        try await publish(context)
        let presentation = CatalogLibraryMetadataPresentation()
        try await load(presentation, context: context)
        func snapshot(_ playlist: Playlist) -> PlaylistSearchSnapshot? {
            presentation.value.playlists.first { $0.id == playlist.localID }
        }
        check(presentation.value.playlists.count == 2 && snapshot(recent) == nil)
        check(snapshot(empty)!.tracks.isEmpty && snapshot(empty)!.matches("quiet") && snapshot(empty)!.matches("empty"))
        check(snapshot(playlist)!.tracks == [.init(title: "Canonical title", artist: "First / Second", album: "Canonical album")])
        check(snapshot(playlist)!.matches("Second") && !snapshot(playlist)!.matches("Legacy title"))
        let initialRevision = presentation.value.revision
        empty.name = "Renamed empty"; empty.descriptionText = "Morning playlist"
        try await load(presentation, context: context)
        check(snapshot(empty)!.matches("morning") && !snapshot(empty)!.matches("quiet"))
        check(presentation.value.revision != initialRevision, "Same-count text edits change the lightweight task identity")
        record.title = "Edited title"; record.artistNames = ["Edited artist"]; record.albumName = "Edited album"
        try await load(presentation, context: context)
        check(snapshot(playlist)!.tracks == [.init(title: "Edited title", artist: "Edited artist", album: "Edited album")])
        record.title = ""
        try await load(presentation, context: context)
        check(snapshot(playlist)!.tracks.first?.title == "", "Published canonical text is authoritative even when blank")
        legacy.name = "Changed legacy"; legacy.artistNames = ["Changed artist"]; legacy.albumName = "Changed album"
        record.title = "Changed legacy"; record.artistNames = ["Changed artist"]; record.albumName = "Changed album"
        try await load(presentation, context: context)
        check(snapshot(playlist)!.tracks == [.init(title: "Changed legacy", artist: "Changed artist", album: "Changed album")])
        entry.track = nil
        try await load(presentation, context: context)
        check(snapshot(playlist)!.tracks == [.init(title: "Changed legacy", artist: "Changed artist", album: "Changed album")], "Canonical metadata remains usable when no legacy track exists")
        record.title = "Restored title"
        entry.playlist = empty
        try await load(presentation, context: context)
        check(snapshot(playlist)!.tracks.isEmpty && snapshot(empty)!.matches("Restored"), "Moving a same-count entry updates both playlist snapshots")
        try await publish(context)
        let stableRevision = presentation.value.revision, stableBuilds = presentation.buildCount
        record.playCount += 1; legacy.playCount += 1
        try await publish(context); try await load(presentation, context: context)
        check(presentation.buildCount == stableBuilds + 1 && presentation.value.revision != stableRevision, "A new published revision refreshes text once even when text is unchanged")
        empty.kind = .recentlyPlayed
        try await load(presentation, context: context)
        check(snapshot(empty) == nil)
        let excludedRecord = LocalTrackRecord(matchKey: "excluded-migrated")
        excludedRecord.title = "Changed legacy"
        context.insert(excludedRecord)
        let excludedEntry = PlaylistEntry(position: 1, playlist: empty, track: legacy)
        excludedEntry.record = excludedRecord
        context.insert(excludedEntry); try await publish(context); try await load(presentation, context: context)
        check(!snapshot(playlist)!.matches("Changed legacy"))
        excludedEntry.playlist = playlist
        try await publish(context); try await load(presentation, context: context)
        check(snapshot(playlist)!.matches("Changed legacy"), "An entry moved from excluded recent history into a normal playlist is observed on save")
        favorites.kind = .playlist
        try await publish(context); try await load(presentation, context: context)
        check(snapshot(favorites)?.name == "Empty favorites")
        recent.kind = .playlist
        try await publish(context); try await load(presentation, context: context)
        check(snapshot(recent)?.name == "Hidden recent", "A previously irrelevant empty playlist becomes searchable after a kind/save change")
        let inserted = Playlist(source: .mock, providerID: "new-empty", name: "Inserted empty")
        context.insert(inserted); try await publish(context); try await load(presentation, context: context)
        check(snapshot(inserted)?.tracks.isEmpty == true)
        let deletedID = inserted.localID
        context.delete(inserted); try await publish(context); try await load(presentation, context: context)
        check(!presentation.value.playlists.contains { $0.id == deletedID })
        print("PASS: playlist search text captures empty playlists and canonical migrated text; same-count text, membership, kind, insertion/deletion invalidation; published playback revision refresh")
    }

    @MainActor static func checkPlaylistSearchScale(count: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-search-metadata-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema(MiuluSchema.models)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: directory.appendingPathComponent("probe.sqlite"))])
        try seedSearchFixture(count: count, container: container)
        let context = ModelContext(container)
        context.autosaveEnabled = false
        try await LibraryReadStore.reload(in: context)
        let presentation = CatalogLibraryMetadataPresentation()
        try await load(presentation, context: context)
        check(presentation.value.playlists.count == 10)
        check(presentation.value.playlists.reduce(0) { $0 + $1.tracks.count } == count)
        check(presentation.value.playlists.allSatisfy { $0.matches("Collaborator") })
        let revision = presentation.value.revision
        for _ in 0..<100 {
            _ = presentation.key(in: context)
            try await load(presentation, context: context)
            check(presentation.value.revision == revision)
        }
        check(presentation.buildCount == 1)
    }

    @MainActor static func seedSearchFixture(count: Int, container: ModelContainer) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let playlists = (0..<10).map { Playlist(source: .mock, providerID: "playlist-\($0)", name: "Playlist \($0)", descriptionText: "Fixture \($0)") }
        playlists.forEach { context.insert($0) }
        for number in 0..<count {
            let record = LocalTrackRecord(matchKey: "track-\(number)")
            record.title = "Track \(number)"
            record.artistNames = ["Artist \(number % 50)", "Collaborator"]
            record.albumName = "Album \(number % 100)"
            context.insert(record)
            let entry = PlaylistEntry(position: number, playlist: playlists[number % 10])
            entry.record = record; context.insert(entry)
        }
        try context.save()
    }
}

private struct PersistentMetadataRow {
    let localID: String?
    let references: Data?
    let isTrack: Bool
    let isFavorite: Bool
    let variantKeys: [String]
}
