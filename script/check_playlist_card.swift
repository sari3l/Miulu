import Foundation
import SwiftData

// Navigation cases consumed by the real related-artist model.
enum Route { case artist(UUID), catalogArtist(MusicArtistSnapshot) }

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

@main struct PlaylistCardChecks {
    @MainActor static func main() async throws {
        let fixture = try BrowseDTOFixture()
        defer { fixture.cleanup() }
        let context = fixture.context
        context.autosaveEnabled = false
        let playlist = Playlist(source: .mock, providerID: "fixture", name: "Card", isEditable: true)
        context.insert(playlist)
        var entries: [PlaylistEntry] = []
        for number in 0..<1000 {
            let record = LocalTrackRecord(matchKey: "card-\(number)")
            record.title = "Song \(number)"
            let reference = CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: "\(number)"),
                                                 playbackID: "\(number)", providerType: nil, lyricID: nil, duration: 200)
            record.providerReferencesData = try JSONEncoder().encode([reference])
            context.insert(record)
            let entry = PlaylistEntry(position: number, addedAt: Date(timeIntervalSince1970: Double(number)), playlist: playlist)
            entry.record = record
            context.insert(entry)
            entries.append(entry)
        }
        try await fixture.publish()
        let card = PlaylistCardPresentation()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.entryCount == 1000 && card.artworkURL == nil)
        for _ in 0..<30 { await card.load(playlistID: playlist.localID, in: context) }
        precondition(card.buildCount == 1, "A missing cover is cached, including every warm request")

        let oldRequest = card.request(playlistID: playlist.localID, in: context)
        entries[800].record!.artworkURL = "https://fixture.invalid/800.png"
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.artworkURL == nil && card.request(playlistID: playlist.localID, in: context) == oldRequest,
                     "Unpublished persistent changes cannot escape the immutable source revision")
        try await fixture.publish()
        precondition(card.request(playlistID: playlist.localID, in: context) != oldRequest)
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.artworkURL == entries[800].record!.artworkURL)
        entries[900].record!.artworkURL = "https://fixture.invalid/900.png"
        entries[900].position = 1
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.artworkURL == entries[900].record!.artworkURL, "One-pass minimum preserves playlist order")
        entries[800].position = 1
        entries[800].addedAt = Date(timeIntervalSince1970: 0)
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.artworkURL == entries[800].record!.artworkURL, "Added date breaks position ties")
        playlist.pictureID = "https://fixture.invalid/direct.png"
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.artworkURL == playlist.pictureID, "Explicit playlist artwork overrides member artwork")
        playlist.pictureID = nil
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.artworkURL == entries[800].record!.artworkURL)
        let beforeRename = card.buildCount
        playlist.name = "Renamed Card"
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.buildCount == beforeRename + 1 && card.artworkURL == entries[800].record!.artworkURL)

        let album = LocalAlbumRecord(matchKey: "card-album")
        album.artworkURL = "https://fixture.invalid/album.png"
        context.insert(album)
        entries[0].record!.album = album
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.artworkURL == album.artworkURL, "Album artwork fallback remains available")
        album.artworkURL = "https://fixture.invalid/album-changed.png"
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.artworkURL == album.artworkURL, "Album metadata invalidates a cached fallback")
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        print("PASS: nil/warm artwork cache, explicit/member/album fallback, position/date order and rename/cover invalidation")

        let addedRecord = LocalTrackRecord(matchKey: "new-member")
        addedRecord.title = "New member"
        addedRecord.artworkURL = "https://fixture.invalid/new-member.png"
        context.insert(addedRecord)
        let inserted = PlaylistEntry(position: -1, playlist: playlist)
        inserted.record = addedRecord
        context.insert(inserted)
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.entryCount == 1001 && card.artworkURL == addedRecord.artworkURL, "New membership refreshes count and cover")
        playlist.entries.removeAll { $0 === inserted }
        context.delete(inserted)
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.entryCount == 1000 && card.artworkURL == album.artworkURL, "Deleted membership cannot leave a cached cover")
        let unrelated = Playlist(source: .mock, providerID: "unrelated", name: "Unrelated", kind: .recentlyPlayed)
        context.insert(unrelated)
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        let beforeUnrelated = card.buildCount
        let otherEntry = PlaylistEntry(position: 0, playlist: unrelated)
        otherEntry.record = entries[100].record
        context.insert(otherEntry)
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.buildCount == beforeUnrelated && card.entryCount == 1000 && card.artworkURL == album.artworkURL, "Published revisions must preserve unrelated playlist isolation")
        print("PASS: actual SwiftData insert/delete invalidation and unrelated-save isolation")

        let replacement = Playlist(source: .mock, providerID: "replacement", name: "Replacement", pictureID: "https://fixture.invalid/replacement.png")
        context.insert(replacement)
        try await fixture.publish()
        let stable = card.buildCount
#if CONTROLLED_CARD_SCHEDULING
        await CardDTOCheckpoint.shared.arm()
#endif
        let cancelled = Task { @MainActor in
            await card.load(playlistID: replacement.localID, in: context)
        }
#if CONTROLLED_CARD_SCHEDULING
        await CardDTOCheckpoint.shared.waitUntilEntered()
#endif
        cancelled.cancel()
#if CONTROLLED_CARD_SCHEDULING
        await CardDTOCheckpoint.shared.release()
#endif
        await cancelled.value
        precondition(card.buildCount == stable, "A cancelled card load cannot apply its detached result")
        await card.load(playlistID: replacement.localID, in: context)
        precondition(card.artworkURL == replacement.pictureID && card.entryCount == 0)
#if CONTROLLED_CARD_SCHEDULING
        await CardDTOCheckpoint.shared.arm()
#endif
        let superseded = Task { @MainActor in
            await card.load(playlistID: playlist.localID, in: context)
        }
#if CONTROLLED_CARD_SCHEDULING
        await CardDTOCheckpoint.shared.waitUntilEntered()
#else
        await Task.yield()
#endif
        await card.load(playlistID: replacement.localID, in: context)
#if CONTROLLED_CARD_SCHEDULING
        await CardDTOCheckpoint.shared.release()
#endif
        await superseded.value
        precondition(card.artworkURL == replacement.pictureID && card.entryCount == 0,
                     "Late work for an older playlist cannot overwrite the newer card")

        // Same-count replacement must refresh artwork even when membership
        // cardinality and the playlist's own metadata remain unchanged.
        let replaced = entries[0]
        let sameCount = PlaylistEntry(position: replaced.position, addedAt: replaced.addedAt, playlist: playlist)
        let sameCountRecord = LocalTrackRecord(matchKey: "same-count-card")
        sameCountRecord.title = "Same count"
        sameCountRecord.artworkURL = "https://fixture.invalid/same-count.png"
        context.insert(sameCountRecord)
        sameCount.record = sameCountRecord
        context.insert(sameCount)
        context.delete(replaced)
        try await fixture.publish()
        await card.load(playlistID: playlist.localID, in: context)
        precondition(card.entryCount == 1000 && card.artworkURL == sameCountRecord.artworkURL,
                     "Same-count membership replacement must not reuse the removed cover")
        sameCountRecord.artworkURL = nil
        sameCountRecord.album = album
        try await fixture.publish()

        let oldRevision = LibraryReadStore.shared(in: context).snapshot
#if CONTROLLED_CARD_SCHEDULING
        let beforeSourceChange = card.artworkURL
#endif
#if CONTROLLED_CARD_SCHEDULING
        await CardDTOCheckpoint.shared.arm()
#endif
        let oldSnapshotLoad = Task { @MainActor in
            await card.load(playlistID: playlist.localID, in: context)
        }
#if CONTROLLED_CARD_SCHEDULING
        await CardDTOCheckpoint.shared.waitUntilEntered()
#else
        await Task.yield()
#endif
        album.artworkURL = "https://fixture.invalid/published-cover.png"
        try await fixture.publish()
        precondition(LibraryReadStore.shared(in: context).snapshot.revision != oldRevision.revision)
#if CONTROLLED_CARD_SCHEDULING
        await CardDTOCheckpoint.shared.release()
        await oldSnapshotLoad.value
        precondition(card.artworkURL == beforeSourceChange,
                     "An obsolete detached result must be rejected even before a replacement load starts")
#endif
        await card.load(playlistID: playlist.localID, in: context)
        await oldSnapshotLoad.value
        precondition(card.artworkURL == album.artworkURL && card.entryCount == 1000,
                     "A late source revision must not overwrite newer published artwork")
        print("PASS: cancelled/retried card load, replaced-playlist generation and stale source revision rejection")

        let snapshot = LibraryReadStore.shared(in: context).snapshot
        let playlistValue = snapshot.playlistsByID[playlist.localID]!
        let replacementValue = snapshot.playlistsByID[replacement.localID]!
        let queue = try await LibraryPlaylistPlayback.tracks(in: playlistValue, context: context)
        precondition(queue.count == 1000, "Playback must not truncate the playlist")
        precondition(queue.map(\.localID) == playlist.orderedEntries.compactMap(\.record?.localID), "The full playback queue preserves position/date order")
        let empty = try await LibraryPlaylistPlayback.tracks(in: replacementValue, context: context)
        precondition(empty.isEmpty, "A genuinely empty completed load remains distinguishable from cancellation")
        let cancelledQueue = Task { @MainActor in
            _ = try await LibraryPlaylistPlayback.tracks(in: playlistValue, context: context)
            return true
        }
        cancelledQueue.cancel()
        do { _ = try await cancelledQueue.value; preconditionFailure("Cancelled queue preparation must throw") }
        catch is CancellationError { }
        print("PASS: full ordered playback queue, valid empty playlist and cancelled preparation")
    }
}

#if CONTROLLED_CARD_SCHEDULING
/// Test-only scheduling gate. The reader, snapshots and card algorithm remain
/// real; the temporary compiler input adds one await in the detached closure.
actor CardDTOCheckpoint {
    static let shared = CardDTOCheckpoint()
    private var armed = false
    private var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func arm() { armed = true; entered = false }
    func waitUntilEntered() async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !entered {
            precondition(ContinuousClock.now < deadline, "Controlled production card task never reached its scheduling gate")
            await Task.yield()
        }
    }
    func suspendIfArmed() async {
        guard armed else { return }
        armed = false; entered = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        let pending = continuation; continuation = nil; pending?.resume()
    }
}
#endif
