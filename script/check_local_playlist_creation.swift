import Foundation
import SwiftData

extension AccountPlaylistLifecycleProbe {
    @MainActor static func menuLibraryAndEditing() async throws {
        let fixture = try PlaylistFixture([:])
        let read = LibraryReadStore.shared(in: fixture.context)
        let a = CatalogSearchImporter.transientTrack(from: track(810, source: .qq))
        let b = CatalogSearchImporter.transientTrack(from: track(811, source: .netease))
        try await fixture.library.saveToLibrary([a], in: fixture.context)
        expect(read.snapshot.tracks.count == 1 && read.snapshot.tracks[0].isInLibrary && !read.snapshot.tracks[0].isFavorite,
               "direct library add does not favorite or create playlist membership")
        expect(try LibraryReadDerivation.library(read.snapshot).values.count == 1,
               "directly saved tracks appear in browse and library search")
        try await fixture.library.toggleFavorite(a, in: fixture.context)
        try await fixture.library.toggleFavorite(a, in: fixture.context)
        expect(read.snapshot.tracks[0].isInLibrary && !read.snapshot.tracks[0].isFavorite,
               "removing favorite preserves explicit library membership through incremental publication")
        let draft = try await fixture.library.createLocalPlaylist(name: "Menu edit test", description: "", in: fixture.context)
        try await fixture.library.add([a, b], to: draft, in: fixture.context)
        let original = read.snapshot.playlistsByID[draft.localID]!.entryIDs
        try await fixture.library.editLocalPlaylist(draft, name: "Edited", description: "changed", artworkReference: "fixture://custom",
            updatesArtwork: true, originalEntryIDs: original, orderedEntryIDs: Array(original.reversed()), in: fixture.context)
        let updated = read.snapshot.playlistsByID[draft.localID]!
        expect(updated.name == "Edited" && updated.pictureID == "fixture://custom" && updated.entryIDs == Array(original.reversed()),
               "metadata, artwork and reordered tracks commit atomically")
        do {
            try await fixture.library.editLocalPlaylist(draft, name: "Stale", description: "", artworkReference: nil,
                updatesArtwork: true, originalEntryIDs: original, orderedEntryIDs: [], in: fixture.context)
            preconditionFailure("Expected stale draft rejection")
        } catch LibraryCollectionStore.CollectionError.playlistChanged {}
        expect(read.snapshot.playlistsByID[draft.localID]!.name == "Edited", "stale edits preserve committed metadata and songs")
        try await fixture.library.editLocalPlaylist(updated, name: "Edited", description: "", artworkReference: nil,
            updatesArtwork: true, originalEntryIDs: updated.entryIDs, orderedEntryIDs: [], in: fixture.context)
        expect(read.snapshot.playlistsByID[draft.localID]!.entryIDs.isEmpty && read.snapshot.playlistsByID[draft.localID]!.pictureID == nil,
               "batch removal and removing custom artwork persist")
        expect(read.snapshot.tracks.first { $0.providerReferences.contains { $0.id.providerID == a.providerID } }!.isInLibrary,
               "removing from a playlist preserves direct library save")
        let fresh = ModelContext(fixture.container)
        let saved = try fresh.fetch(FetchDescriptor<LocalTrackRecord>()).filter(\.isExplicitlySaved)
        expect(saved.count == 1 && saved[0].isInLibrary, "direct library membership survives a fresh database reader")

        let first = try await fixture.library.createLocalPlaylist(name: "Destination one", description: "", initialTrack: a, in: fixture.context)
        let second = try await fixture.library.createLocalPlaylist(name: "Destination two", description: "", in: fixture.context)
        let batch = await fixture.library.addToPlaylists([a, b], destinations: [first, second, first], in: fixture.context)
        expect(batch.failures.isEmpty && batch.destinations.count == 2 && batch.addedTrackCount == 2,
               "multiple destination result counts songs once across playlists and ignores duplicate destinations")
        expect(read.snapshot.playlistsByID[first.localID]!.entryIDs.count == 2 && read.snapshot.playlistsByID[second.localID]!.entryIDs.count == 2,
               "skip-duplicates fills partial albums without removing existing entries")
        let skipped = await fixture.library.addToPlaylists([a, b], destinations: [first, second], in: fixture.context)
        expect(skipped.addedTrackCount == 0 && skipped.destinations.count == 2,
               "all-existing selection does not claim any new additions")
        let repeated = await fixture.library.addToPlaylists([a, b], destinations: [first, second], in: fixture.context, allowingDuplicates: true)
        expect(repeated.addedTrackCount == 2 && read.snapshot.playlistsByID[first.localID]!.entryIDs.count == 4,
               "add again preserves explicit repeated songs and reports actual added count")
        let originalRepeated = read.snapshot.playlistsByID[first.localID]!
        try await fixture.library.editLocalPlaylist(originalRepeated, name: first.name, description: "", artworkReference: nil,
            updatesArtwork: false, originalEntryIDs: originalRepeated.entryIDs, orderedEntryIDs: Array(originalRepeated.entryIDs.reversed()), in: fixture.context)
        expect(read.snapshot.playlistsByID[first.localID]!.entryIDs.count == 4,
               "intentional repeats survive normalization and reordering before original entries")
        let persistedRepeats = try ModelContext(fixture.container).fetch(FetchDescriptor<PlaylistEntry>()).filter { $0.playlist?.localID == first.localID }
        expect(persistedRepeats.count == 4 && persistedRepeats.filter(\.isIntentionalDuplicate).count == 2,
               "repeated entries persist with explicit duplicate markers")
        try await fixture.library.toggle([a, b], in: first, context: fixture.context)
        expect(read.snapshot.playlistsByID[first.localID]!.entryIDs.isEmpty,
               "cancelling a complete album removes all matching occurrences")
        try await fixture.library.deleteLocalPlaylist(second, in: fixture.context)
        let partial = await fixture.library.addToPlaylists([a], destinations: [second, first], in: fixture.context)
        expect(partial.destinations.count == 1 && partial.failures.count == 1 && partial.addedTrackCount == 1,
               "one failed destination does not hide successful additions to another playlist")
    }

    @MainActor static func multiplePlaylistMembership() async throws {
        let qqService = PlaylistFixtureService(.qq)
        let neteaseService = PlaylistFixtureService(.netease)
        let fixture = try PlaylistFixture([.qq: qqService, .netease: neteaseService])
        let remote = try await fixture.addPlaylist("QQ destination", account: account("one"))
        let foreign = try await fixture.addPlaylist("Netease destination", account: account("one", source: .netease))
        let song = MusicTrackSnapshot(source: .qq, catalogID: "601", playbackID: "mid601", providerType: 7,
            title: "Shared song", artists: ["Singer"], album: "Album", pictureID: "fixture://song-cover",
            lyricID: nil, duration: 200)
        let selected = CatalogSearchImporter.transientTrack(from: song)
        let firstValue = try await fixture.library.createLocalPlaylist(name: "Mix one", description: "",
            initialTrack: selected, in: fixture.context)
        let secondValue = try await fixture.library.createLocalPlaylist(name: "Mix two", description: "", in: fixture.context)
        let read = LibraryReadStore.shared(in: fixture.context)
        let first = FixturePlaylist(firstValue, read: read)
        let second = FixturePlaylist(secondValue, read: read)
        expect(first.value.resolvedArtworkURL == "fixture://song-cover",
               "app playlist resolves its first song artwork when no custom cover exists")
        let destinations = fixture.library.eligibleDestinations(for: selected,
            playlists: read.snapshot.playlists, snapshot: read.snapshot)
        expect(Set(destinations.map(\.localID)) == [remote.localID, second.localID],
               "a song already in one mix can still be added to its own provider and another mix")

        try await fixture.library.add(selected, to: remote, in: fixture.context)
        try await fixture.library.add(selected, to: second, in: fixture.context)
        let calls = await qqService.mutationCalls()
        expect(calls.count == 1 && calls[0].method == "add" && calls[0].playlist == "QQ destination"
               && calls[0].id == "601" && calls[0].type == 7,
               "provider playlist addition synchronizes through the provider with its exact song ID and type")
        expect(await neteaseService.mutationCalls().isEmpty,
               "adding QQ and app-owned playlists does not write to the other provider")
        let recordingID = first.entries[0].record!.localID
        expect(read.snapshot.playlistIDsByRecordingID[recordingID] == [first.localID, second.localID, remote.localID],
               "one recording belongs to two app playlists and its provider playlist at the same time")
        expect(first.entries.count == 1 && second.entries.count == 1 && remote.entries.count == 1,
               "adding another playlist preserves every existing membership")
        expect(second.value.resolvedArtworkURL == "fixture://song-cover",
               "adding the first song replaces an empty app playlist cover")

        try await fixture.library.add(selected, to: remote, in: fixture.context)
        expect(await qqService.mutationCalls().count == 1 && remote.entries.count == 1,
               "repeated provider adds neither duplicate songs nor repeat synchronization")
        let differentSource = CatalogSearchImporter.transientTrack(from: track(602, source: .netease))
        do {
            try await fixture.library.add(differentSource, to: remote, in: fixture.context)
            preconditionFailure("Expected source mismatch")
        } catch LibraryCollectionStore.CollectionError.incompatibleSource { }
        try await fixture.library.add(differentSource, to: second, in: fixture.context)
        expect(second.entries.compactMap(\.resolvedSourceIdentity) == ["qq:mid601", "netease:track-602"]
               && first.entries.count == 1 && remote.entries.count == 1,
               "the app mix accepts another provider while provider and sibling playlists remain unchanged")
        expect(fixture.library.eligibleDestinations(for: selected,
            playlists: read.snapshot.playlists, snapshot: read.snapshot).isEmpty,
               "completed additions exclude only existing memberships and incompatible destinations")
        await qqService.enqueueTracks(.init(value: [song]), playlistID: "QQ destination")
        try await fixture.library.refreshAccountPlaylist(remote, context: fixture.context, forceRefresh: true)
        expect(remote.entries.count == 1 && first.entries.count == 1 && second.entries.count == 2,
               "refreshing the provider playlist preserves independent mixed playlist memberships")
        try await fixture.library.toggle([selected, differentSource], in: second.value, context: fixture.context)
        expect(second.entries.isEmpty && first.entries.count == 1 && remote.entries.count == 1,
               "canceling a complete collection removes only the destination playlist memberships")
        try await fixture.library.toggle([selected, differentSource], in: second.value, context: fixture.context)
        expect(second.entries.count == 2, "canceled collections can be added again")
        try await fixture.library.toggle([selected], in: remote.value, context: fixture.context)
        expect(remote.entries.isEmpty && first.entries.count == 1 && second.entries.count == 2,
               "account playlist selection can be canceled without changing local playlists")
        try await fixture.library.toggle([selected], in: remote.value, context: fixture.context)
        expect(remote.entries.count == 1, "account playlist selection can be re-added after canceling")
        _ = foreign
    }

    @MainActor static func localPlaylistCreation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("library.sqlite")
        let saveFailure = PlaylistSaveFailure()
        let fixture = try PlaylistFixture([:], diskURL: storeURL, writeHooks: .init(beforeSave: {
            if saveFailure.enabled { throw PlaylistProbeError.unavailable }
        }))
        let qq = CatalogSearchImporter.transientTrack(from: track(501, source: .qq))
        let netease = CatalogSearchImporter.transientTrack(from: track(502, source: .netease))
        let created = try await fixture.library.createLocalPlaylist(
            name: "  Mixed songs  ", description: "Both providers", initialTrack: qq,
            artworkReference: "playlist-artwork:11111111-1111-1111-1111-111111111111", in: fixture.context
        )
        let read = LibraryReadStore.shared(in: fixture.context)
        let playlist = FixturePlaylist(created, read: read)
        expect(created.name == "Mixed songs" && created.ownership == .local && created.acceptsMixedSources,
               "create-from-song makes an app-owned mixed-source playlist without an account")
        expect(playlist.entries.count == 1 && playlist.entries.first?.resolvedSourceIdentity == "qq:track-501",
               "initial song and playlist are published together with the provider playback ID")
        let destinations = fixture.library.eligibleDestinations(for: netease, playlists: [playlist.value], snapshot: read.snapshot)
        expect(destinations.map(\.localID) == [created.localID], "app playlist accepts a different provider")
        try await fixture.library.add(netease, to: playlist.value, in: fixture.context)
        try await fixture.library.add(qq, to: playlist.value, in: fixture.context)
        expect(playlist.entries.count == 2, "adding a second provider preserves order and duplicate adds remain idempotent")
        expect(playlist.entries.compactMap(\.resolvedSourceIdentity) == ["qq:track-501", "netease:track-502"],
               "mixed membership retains both source and playback identities")

        do {
            _ = try await fixture.library.createLocalPlaylist(name: "mixed SONGS", description: "", initialTrack: netease, in: fixture.context)
            preconditionFailure("Expected duplicate-name rejection")
        } catch LibraryCollectionStore.CollectionError.duplicateName { }
        expect(read.snapshot.playlists.count == 1 && playlist.entries.count == 2,
               "duplicate-name rejection leaves the original playlist and membership intact")

        saveFailure.enabled = true
        do {
            _ = try await fixture.library.createLocalPlaylist(name: "Failed save", description: "",
                initialTrack: CatalogSearchImporter.transientTrack(from: track(503)), in: fixture.context)
            preconditionFailure("Expected save failure")
        } catch PlaylistProbeError.unavailable { }
        saveFailure.enabled = false
        let reader = ModelContext(fixture.container)
        let savedPlaylists = try reader.fetch(FetchDescriptor<Playlist>())
        let entryCount = try reader.fetchCount(FetchDescriptor<PlaylistEntry>())
        let trackCount = try reader.fetchCount(FetchDescriptor<LocalTrackRecord>())
        expect(savedPlaylists.count == 1 && entryCount == 2 && trackCount == 2,
               "failed save rolls back the new playlist, initial membership and imported recording together")
        expect(read.snapshot.playlists.count == 1 && !fixture.context.hasChanges,
               "failed creation does not leak into the published UI or leave main-context edits")

        try await fixture.library.add([qq, netease, qq], to: playlist.value, in: fixture.context)
        expect(playlist.entries.count == 2, "batch add deduplicates existing membership and repeated input")
        saveFailure.enabled = true
        do {
            let third = CatalogSearchImporter.transientTrack(from: track(504, source: .qq))
            let fourth = CatalogSearchImporter.transientTrack(from: track(505, source: .netease))
            try await fixture.library.add([third, fourth], to: playlist.value, in: fixture.context)
            preconditionFailure("Expected batch save failure")
        } catch PlaylistProbeError.unavailable { }
        saveFailure.enabled = false
        expect(playlist.entries.count == 2, "failed batch addition leaves no partial membership")
        expect(read.snapshot.tracksByID.count == 2, "failed batch addition rolls back newly imported recordings")
        expect(read.snapshot.playlistsByID[created.localID]?.pictureID == "playlist-artwork:11111111-1111-1111-1111-111111111111",
               "custom cover remains after single and batch additions")

        try await fixture.library.toggle([qq], in: playlist.value, context: fixture.context)
        expect(!LibraryCollectionStore.contains(qq, in: playlist.value, snapshot: read.snapshot)
               && LibraryCollectionStore.contains(netease, in: playlist.value, snapshot: read.snapshot),
               "canceling one song makes a complete album partial immediately")
        try await fixture.library.toggle([qq, netease], in: playlist.value, context: fixture.context)
        expect(playlist.entries.count == 2, "toggling a partial album fills only missing songs")

        saveFailure.enabled = true
        do {
            try await fixture.library.toggle([qq, netease], in: playlist.value, context: fixture.context)
            preconditionFailure("Expected batch removal failure")
        } catch PlaylistProbeError.unavailable { }
        saveFailure.enabled = false
        expect(playlist.entries.count == 2, "failed album cancellation leaves every membership intact")
        try await fixture.library.toggle([qq, netease, qq], in: playlist.value, context: fixture.context)
        expect(playlist.entries.isEmpty && read.snapshot.tracksByID.count == 2,
               "canceling a complete album deduplicates input and preserves library recordings")
        try await fixture.library.toggle([qq, netease], in: playlist.value, context: fixture.context)
        expect(playlist.entries.compactMap(\.resolvedSourceIdentity) == ["qq:track-501", "netease:track-502"],
               "reselecting an album restores all tracks in album order")

        let reopened = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [
            ModelConfiguration(url: storeURL, cloudKitDatabase: .none)
        ])
        let durable = try ModelContext(reopened).fetch(FetchDescriptor<Playlist>())
        expect(durable.count == 1 && durable[0].ownership == .local && durable[0].name == "Mixed songs",
               "app-owned playlist survives reopening the SQLite store")
        expect(durable[0].pictureID == "playlist-artwork:11111111-1111-1111-1111-111111111111", "custom artwork reference survives reopening")
        expect(durable[0].orderedEntries.compactMap(\.resolvedSourceIdentity) == ["qq:track-501", "netease:track-502"],
               "reopened mixed playlist retains order and provider identities")
    }
}
