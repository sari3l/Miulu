import Foundation
import SwiftData

extension AccountPlaylistLifecycleProbe {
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
            name: "  Mixed songs  ", description: "Both providers", initialTrack: qq, in: fixture.context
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

        let reopened = try ModelContainer(for: Schema(ElkSchema.models), configurations: [
            ModelConfiguration(url: storeURL, cloudKitDatabase: .none)
        ])
        let durable = try ModelContext(reopened).fetch(FetchDescriptor<Playlist>())
        expect(durable.count == 1 && durable[0].ownership == .local && durable[0].name == "Mixed songs",
               "app-owned playlist survives reopening the SQLite store")
        expect(durable[0].orderedEntries.compactMap(\.resolvedSourceIdentity) == ["qq:track-501", "netease:track-502"],
               "reopened mixed playlist retains order and provider identities")
    }
}
