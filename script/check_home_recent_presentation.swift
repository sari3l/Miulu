import Foundation
import SwiftData

// Only non-target artwork/navigation/playback dependencies are stubbed. The
// presentation, grouping, observation, projections and SwiftData models are real.
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}
enum Route {}
func albumArtworkSeed(_ album: Album) -> String { album.localID.uuidString }
struct PlayerController {
    var currentTrack: Track?
    var queueOriginAlbumLocalID: UUID?
    var queueOriginCatalogAlbumID: CatalogEntityID?
    var queueOriginTitle: String?
    var hasAlbumQueueOrigin = false
}

@main struct HomeRecentPresentationProbe {
    @MainActor static var failures: [String] = []
    @MainActor static func check(_ condition: Bool, _ message: String) {
        if condition { print("PASS: \(message)") }
        else { failures.append(message); print("FAIL: \(message)") }
    }

    @MainActor static func main() async throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let recent = Playlist(source: .mock, providerID: "recent-probe", name: "Recent", kind: .recentlyPlayed)
        context.insert(recent)
        let albums = try (0..<20).map { number in
            let album = LocalAlbumRecord(matchKey: "recent-album-\(number)")
            album.title = "Album \(number)"
            album.artworkURL = "https://fixture.invalid/album-\(number).png"
            album.providerReferencesData = try JSONEncoder().encode([CatalogEntityID(source: .qq, kind: .album, providerID: "album-\(number)")])
            context.insert(album)
            return album
        }
        var entries: [PlaylistEntry] = []
        for number in 0..<200 {
            entries.append(try makeEntry(number: number, playlist: recent, album: albums[number / 10], context: context))
        }
        try await publish(context)
        let presentation = HomeRecentlyPlayedPresentation()
        await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(presentation.items.count == 12, "Recent shelf is capped at 12 groups")
        check(presentation.items.first?.title == "Album 19", "Most recent album is first")
        check(presentation.items.allSatisfy { $0.tracks.count == 10 }, "Visible album queues retain all their tracks after the group limit")
        check(presentation.items.first?.tracks.map(\.name) == (190..<200).reversed().map { "Song \($0)" }, "Tracks within an album preserve recent-play order")
        let first = presentation.items.first!.representativeTrack
        for _ in 0..<30 { await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot) }
        check(presentation.buildCount == 1 && presentation.items.first?.representativeTrack === first,
              "30 warm loads reuse projected objects without rebuilding")

        let oldKey = presentation.key(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        entries[199].record!.title = "Renamed Song"
        entries[199].record!.artistNames = ["Renamed Artist"]
        albums[19].title = "Renamed Album"
        albums[19].artworkURL = "https://fixture.invalid/changed.png"
        check(presentation.key(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot) == oldKey, "Unpublished metadata leaves the DTO task key unchanged")
        await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(presentation.items.first?.title == "Album 19", "Unpublished metadata cannot mutate retained display projections")
        try await publish(context)
        check(presentation.key(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot) != oldKey, "Published metadata revision changes the SwiftUI task key")
        await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(presentation.items.first?.title == "Renamed Album"
              && presentation.items.first?.representativeTrack.name == "Renamed Song"
              && presentation.items.first?.subtitle == "专辑 · Renamed Artist"
              && presentation.items.first?.artworkURL == "https://fixture.invalid/changed.png",
              "Track and album metadata refresh the cached presentation")

        entries[0].lastPlayedAt = Date(timeIntervalSince1970: 10_000)
        try await publish(context)
        await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(presentation.items.first?.title == "Album 0" && presentation.items.first?.tracks.first?.name == "Song 0",
              "Recent-play timestamp mutation reorders groups and queues with unchanged membership")
        entries[1].lastPlayedAt = entries[0].lastPlayedAt
        entries[1].position = -1
        try await publish(context)
        await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(presentation.items.first?.tracks.first?.name == "Song 1", "Position breaks equal recent-play timestamp ties")

        let newEntry = try makeEntry(number: 201, playlist: recent, album: albums[0], context: context)
        newEntry.lastPlayedAt = Date(timeIntervalSince1970: 20_000)
        entries.append(newEntry)
        try await publish(context)
        await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(presentation.items.first?.tracks.count == 11 && presentation.items.first?.tracks.first?.name == "Song 201",
              "Query membership insertion refreshes the album queue")
        entries.removeAll { $0 === newEntry }
        context.delete(newEntry)
        try await publish(context)
        await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(presentation.items.first?.tracks.count == 10 && !presentation.items.flatMap(\.tracks).contains { $0.name == "Song 201" },
              "Query membership deletion removes the cached track")

        let other = Playlist(source: .mock, providerID: "other-probe", name: "Other", kind: .recentlyPlayed)
        context.insert(other)
        entries[1].playlist = other
        try await publish(context)
        await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(presentation.items.first?.tracks.count == 9, "Observed playlist reassignment filters an unchanged entry-ID list")
        entries[1].playlist = recent
        try await publish(context)
        await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(presentation.items.first?.tracks.count == 10, "Observed playlist reassignment restores membership")
        await presentation.load(playlistID: nil, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(presentation.items.isEmpty, "Removing the recent playlist clears the shelf")
        await presentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)

        // Cancel after the actual cooperative loop has started. A sufficiently
        // large real-model fixture makes the first yield observable, without
        // asserting an arbitrary timing limit for the host running this test.
        var longEntries: [PlaylistEntry] = []
        for number in 0..<1000 {
            longEntries.append(try makeEntry(number: 10_000 + number, playlist: other, album: albums[19], context: context))
        }
        try await publish(context)
        let longPresentation = HomeRecentlyPlayedPresentation()
        await longPresentation.load(playlistID: other.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        let originalBuildCount = longPresentation.buildCount
        longEntries[999].record!.title = "Changed during cancelled refresh"
        try await publish(context)
        var started = false
        var finished = false
        let interrupted = Task { @MainActor in
            started = true
            await longPresentation.load(playlistID: other.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
            finished = true
        }
        while !started { await Task.yield() }
        check(!finished, "Cancellation fixture reached an in-flight cooperative refresh")
        interrupted.cancel()
        await interrupted.value
        check(longPresentation.buildCount == originalBuildCount, "Cancelled refresh does not commit partial results")
        await longPresentation.load(playlistID: other.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        check(longPresentation.items.first?.representativeTrack.name == "Changed during cancelled refresh",
              "Cancelled metadata refresh remains retryable for the same published revision")

        let competingPresentation = HomeRecentlyPlayedPresentation()
        var competingStarted = false
        var competingFinished = false
        let obsolete = Task { @MainActor in
            competingStarted = true
            await competingPresentation.load(playlistID: other.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
            competingFinished = true
        }
        while !competingStarted { await Task.yield() }
        check(!competingFinished, "Generation fixture reached an in-flight old playlist load")
        await competingPresentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        await obsolete.value
        check(competingPresentation.items.first?.title == "Album 0", "Superseded playlist work cannot overwrite the newer shelf")
        var warmRaceStarted = false
        let warmRace = Task { @MainActor in
            warmRaceStarted = true
            await competingPresentation.load(playlistID: other.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        }
        while !warmRaceStarted { await Task.yield() }
        await competingPresentation.load(playlistID: recent.localID, snapshot: LibraryReadStore.shared(in: context).snapshot)
        await warmRace.value
        check(competingPresentation.items.first?.title == "Album 0", "A warm shelf request revokes a pending different playlist generation")
        let visible = competingPresentation.items.first!.representativeTrack
        let cancelled = Task { @MainActor in await competingPresentation.load(playlistID: nil, snapshot: LibraryReadStore.shared(in: context).snapshot) }
        cancelled.cancel()
        await cancelled.value
        check(competingPresentation.items.first?.representativeTrack === visible, "A pre-cancelled empty load cannot erase visible items")

        print("CONTRACT: unsaved edits preserve the published DTO; explicit saved worker reload publishes metadata/membership revisions")
        if !failures.isEmpty {
            print("FAILED \(failures.count) home recent presentation checks")
            exit(1)
        }
        print("PASS: all home recent presentation semantic regressions")
    }

    @MainActor static func publish(_ context: ModelContext) async throws {
        try context.save()
        try await LibraryReadStore.reload(in: context)
    }

    @MainActor static func makeEntry(number: Int, playlist: Playlist, album: LocalAlbumRecord, context: ModelContext) throws -> PlaylistEntry {
        let record = LocalTrackRecord(matchKey: "recent-song-\(number)")
        record.title = "Song \(number)"
        record.artistNames = ["Artist"]
        record.albumName = album.title
        record.album = album
        record.duration = 200
        let reference = CatalogTrackReference(id: .init(source: .qq, kind: .track, providerID: "\(number)"), playbackID: "\(number)", providerType: nil, lyricID: nil, duration: 200)
        record.providerReferencesData = try JSONEncoder().encode([reference])
        context.insert(record)
        let entry = PlaylistEntry(position: number, addedAt: Date(timeIntervalSince1970: Double(number)), lastPlayedAt: Date(timeIntervalSince1970: Double(number)), playlist: playlist)
        entry.record = record
        context.insert(entry)
        return entry
    }
}
