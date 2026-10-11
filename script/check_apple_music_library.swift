import Foundation
import SwiftData

/// No MusicKit tokens, system accounts or actual network are reachable here.
actor AppleLibraryFixtureTransport: AppleMusicLibraryTransport {
    private var current: AppleMusicLibrarySession? = .init(developerToken: "fixture", userToken: "one")
    private var responses: [(Data, Int)] = []
    private var requests: [URLRequest] = []
    private var switchAfterResponse = false
    func session() -> AppleMusicLibrarySession? { current }
    func setUser(_ value: String?) { current = value.map { .init(developerToken: "fixture", userToken: $0) } }
    func enqueue(_ json: String, status: Int = 200) { responses.append((Data(json.utf8), status)) }
    func switchAfterNextResponse() { switchAfterResponse = true }
    func sent() -> [URLRequest] { requests }
    func response(for request: URLRequest, session: AppleMusicLibrarySession) throws -> (Data, Int) {
        precondition(session.userToken == current?.userToken, "A request used another session's credentials")
        requests.append(request)
        precondition(!responses.isEmpty, "Unexpected Apple Music HTTP request")
        if switchAfterResponse { switchAfterResponse = false; setUser("two") }
        return responses.removeFirst()
    }
}

extension AccountPlaylistLifecycleProbe {
    @MainActor static func appleMusicLibrary() async throws {
        let transport = AppleLibraryFixtureTransport()
        let client = AppleMusicLibraryClient(transport: transport)
        let owner = try await client.account()!
        await transport.enqueue(#"{"data":[{"id":"p.one","type":"library-playlists","attributes":{"name":"My songs","canEdit":true,"artwork":{"url":"https://example.invalid/{w}x{h}.{f}"}}}],"next":"/v1/me/library/playlists?offset=100&limit=100"}"#)
        await transport.enqueue(#"{"data":[{"id":"p.readonly","type":"library-playlists","attributes":{"name":"Shared","canEdit":false}},{"id":"p.two","type":"library-playlists","attributes":{"name":"New songs","canEdit":true}}]}"#)
        let headers = try await client.playlists(for: owner)
        expect(headers.count == 3 && headers[0].isEditable && !headers[1].isEditable,
               "all library pages preserve server edit permissions")
        expect(headers[0].artworkURL == "https://example.invalid/600x600.jpg" && !headers[0].allowsRemovingTracks,
               "library headers have rendered artwork and append-only capability")
        await transport.enqueue(#"{"data":[{"id":"i.one","type":"library-songs","attributes":{"name":"Unified song","artistName":"Fixture Artist","albumName":"Fixture Album","durationInMillis":200000,"playParams":{"catalogId":"1001"}}},{"id":"v.one","type":"library-music-videos","attributes":{"name":"Video"}}],"next":"/v1/me/library/playlists/p.one/tracks?offset=100"}"#)
        await transport.enqueue(#"{"data":[{"id":"i.uploaded","type":"library-songs","attributes":{"name":"Uploaded song","artistName":"Fixture Artist","albumName":"Fixture Album","durationInMillis":123000,"playParams":{"catalogId":"0"}}}]}"#)
        let songs = try await client.tracks(id: "p.one", owner: owner.id)
        expect(songs.count == 2 && songs[0].catalogID == "1001" && songs[0].playbackID == "1001"
               && songs[1].playbackID == "library:i.uploaded" && songs[1].duration == 123,
               "paged songs retain catalog playback identity and library-only identity; videos are excluded")
        let mutation = try await client.mutationContext(owner: owner.id)
        await transport.enqueue("", status: 204)
        try await client.add(id: songs[0].catalogID, to: "p.two", context: mutation)
        await transport.enqueue("", status: 204)
        try await client.add(id: songs[1].catalogID, to: "p.two", context: mutation)
        let posts = await transport.sent().filter { $0.httpMethod == "POST" }
        let bodies = try posts.map { try JSONSerialization.jsonObject(with: $0.httpBody!) as! [String: [[String: String]]] }
        expect(posts.count == 2 && posts.allSatisfy { $0.url?.path == "/v1/me/library/playlists/p.two/tracks" }
               && bodies[0]["data"] == [["id": "1001", "type": "songs"]]
               && bodies[1]["data"] == [["id": "i.uploaded", "type": "library-songs"]],
               "additions use the documented POST endpoint with each song's correct resource type")
        let sentBeforeSwitch = await transport.sent().count
        await transport.setUser("two")
        do {
            try await client.add(id: "1001", to: "p.two", context: mutation)
            preconditionFailure("Old-account write should fail")
        } catch is CancellationError { }
        expect(await transport.sent().count == sentBeforeSwitch, "old-account additions stop before HTTP")
        await transport.setUser("one")
        await transport.enqueue(#"{"data":[]}"#)
        await transport.switchAfterNextResponse()
        do {
            _ = try await client.tracks(id: "p.one", owner: owner.id)
            preconditionFailure("Late old-account read should fail")
        } catch is CancellationError { }
        await transport.setUser("one")
        await transport.enqueue(#"{"data":[],"next":"https://example.invalid/v1/me/library/playlists"}"#)
        let beforeForeignPage = await transport.sent().count
        do {
            _ = try await client.playlists(for: owner)
            preconditionFailure("Foreign pagination should fail")
        } catch MusicServiceError.invalidResponse { }
        expect(await transport.sent().count == beforeForeignPage + 1, "pagination cannot send credentials to another host")
        await transport.enqueue(#"{"data":[],"next":"/v1/me/library/playlists?limit=100"}"#)
        do {
            _ = try await client.playlists(for: owner)
            preconditionFailure("Repeating pagination should fail")
        } catch MusicServiceError.invalidResponse { }
        await transport.enqueue("", status: 403)
        do {
            try await client.add(id: "1001", to: "p.readonly", context: mutation)
            preconditionFailure("Forbidden write should fail")
        } catch MusicServiceError.requestFailed { }
        await transport.setUser(nil)
        expect(try await client.account() == nil, "revoked system access removes the library account")

        // Exercise the real collection store, canonical importer and SwiftData
        // transactions using snapshots decoded by the production Apple client.
        let service = PlaylistFixtureService(.appleMusic)
        let fixture = try PlaylistFixture([.appleMusic: service])
        let account = account("one", source: .appleMusic)
        fixture.sessions.values[.appleMusic] = .init(accountID: account.id, version: 0)
        await service.enqueueLists(.init(value: headers), userID: "one")
        try await fixture.library.syncAccountPlaylists(accounts: [account], context: fixture.context, forceRefresh: true)
        let read = LibraryReadStore.shared(in: fixture.context)
        let first = read.snapshot.playlists.first { $0.providerID == "p.one" }!
        let destination = read.snapshot.playlists.first { $0.providerID == "p.two" }!
        let readonly = read.snapshot.playlists.first { $0.providerID == "p.readonly" }!
        expect(destination.canAddTracks && !destination.canRemoveEntries && !destination.canMoveEntries
               && !readonly.canAddTracks, "playlist capabilities survive the shared header writer and read store")
        var original = MusicTrackSnapshot(source: .qq, catalogID: "qq-1001", playbackID: "qq-1001",
            title: "Unified song", artists: ["Fixture Artist"], album: "Fixture Album", pictureID: nil, lyricID: nil, duration: 200)
        original.alternateProviders = songs[0].providerReferences
        let local = try await fixture.library.createLocalPlaylist(name: "Local", description: "",
            initialTrack: CatalogSearchImporter.transientTrack(from: original), in: fixture.context)
        await service.enqueueTracks(.init(value: [songs[0], songs[0]]), playlistID: first.providerID)
        try await fixture.library.refreshAccountPlaylist(first, context: fixture.context, forceRefresh: true)
        expect(read.snapshot.tracks.count == 1 && read.snapshot.playlistsByID[first.localID]?.count == 1,
               "Apple playlist imports reuse the unified recording and deduplicate provider membership")
        let recording = read.snapshot.tracks[0]
        let qqReference = recording.providerReferences.first { $0.id.source == .qq }!
        let displayed = read.snapshot.displayTrack(id: recording.localID, reference: qqReference)!
        expect(displayed.source == .qq && destination.accepts(displayed),
               "a unified song displayed through QQ can use its verified Apple endpoint")
        let eligible = fixture.library.eligibleDestinations(for: displayed, playlists: read.snapshot.playlists, snapshot: read.snapshot)
        expect(eligible.contains { $0.localID == destination.localID } && !eligible.contains { $0.localID == first.localID },
               "shared add menu filters duplicate Apple membership using the destination endpoint")
        try await fixture.library.add(displayed, to: destination, in: fixture.context)
        try await fixture.library.add(displayed, to: destination, in: fixture.context)
        let calls = await service.mutationCalls()
        expect(calls.count == 1 && calls[0].id == "1001" && calls[0].playlist == "p.two",
               "shared add logic sends the Apple ID exactly once instead of the displayed QQ ID")
        let entries = read.snapshot.playlistsByID[destination.localID]!.orderedEntries(in: read.snapshot)
        expect(entries.count == 1 && entries[0].providerReference?.id.source == .appleMusic
               && entries[0].recordingID == displayed.canonicalID && read.snapshot.tracks.count == 1,
               "remote addition commits an Apple membership to the same unified recording")
        let unsupported = CatalogSearchImporter.transientTrack(from: track(909, source: .qq))
        do {
            try await fixture.library.add(unsupported, to: destination, in: fixture.context)
            preconditionFailure("Unmapped provider addition should fail")
        } catch LibraryCollectionStore.CollectionError.incompatibleSource { }
        do {
            try await fixture.library.remove(entries[0], from: destination, in: fixture.context)
            preconditionFailure("Append-only removal should fail")
        } catch LibraryCollectionStore.CollectionError.playlistNotEditable { }
        let localEntry = read.snapshot.playlistsByID[local.localID]!.orderedEntries(in: read.snapshot)[0]
        do {
            try await fixture.library.move(localEntry, from: local, to: destination, in: fixture.context)
            preconditionFailure("Uncompensatable move should fail")
        } catch LibraryCollectionStore.CollectionError.playlistNotEditable { }
        expect(await service.mutationCalls().count == 1 && read.snapshot.playlistsByID[local.localID]?.count == 1,
               "unmapped adds and unsupported remove/move never alter remote or local membership")
        let saved = try fixture.savedPlaylists().first { $0.providerID == "p.two" }!
        expect(saved.entries.count == 1 && saved.allowsRemovingTracks == false,
               "membership and append-only capability are durable in SwiftData")
        print("PASS: Apple library pagination, session boundaries, mutation API, canonical song import and shared playlist editing")
    }
}
