import Foundation
import Observation
import SwiftData

// The navigation shell is irrelevant to route selection; retain the real
// provider snapshot payloads and UUIDs for equality assertions.
enum Route: Hashable {
    case artist(UUID), album(UUID)
    case catalogArtist(MusicArtistSnapshot), catalogAlbum(MusicAlbumSnapshot)
}
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

@main struct PlayerDestinationsProbe {
    static func log(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }

    @MainActor static func main() async throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let track = Track(source: .qq, providerID: "track", playbackID: "play", name: "Title", duration: 30)
        let artist = Artist(source: .netease, providerID: "artist-old", name: "Old artist")
        let album = Album(source: .qq, providerID: "album-old", name: "Old album")
        let record = LocalTrackRecord(matchKey: "record")
        // Only canonical fixture data is persisted. UI adapters stay detached
        // and receive the same immutable values published by production.
        context.insert(record)
        let remoteArtist = MusicArtistSnapshot(source: .joox, providerID: "remote-artist", name: "Snapshot artist")
        let remoteAlbum = MusicAlbumSnapshot(source: .netease, providerID: "remote-album", title: "Snapshot album")
        let empty = snapshot()
        let artistOnly = snapshot(artistSnapshots: [remoteArtist])
        let albumOnly = snapshot(albumSnapshot: remoteAlbum)
        let namesOnly = snapshot(names: ["Display artist"], artistSnapshots: [])
        var malformed = try JSONSerialization.jsonObject(with: JSONEncoder().encode(artistOnly)) as! [String: Any]
        malformed["duration"] = "invalid-number"
        let payloads: [Data?] = [nil, try JSONEncoder().encode(empty),
            try JSONEncoder().encode(artistOnly), try JSONEncoder().encode(albumOnly),
            try JSONEncoder().encode(namesOnly), Data("invalid-json".utf8),
            try JSONSerialization.data(withJSONObject: malformed)]
        var comparisons = 0
        for source in [CatalogSource.mock, .qq] {
            track.source = source
            for hasArtist in [false, true] {
                track.artists = hasArtist ? [artist] : []
                for albumName in ["", "   ", "Stored album"] {
                    track.albumName = albumName
                    // For mock entries, only actual relationships create routes.
                    track.album = albumName == "Stored album" ? album : nil
                    for fallback in 0..<4 {
                        track.artistNames = fallback == 1 ? ["Track credit"] : []
                        record.artistNames = fallback == 2 ? ["Canonical credit"] : []
                        record.albumName = fallback == 3 ? "Canonical album" : "  "
                        try context.save()
                        try await LibraryReadStore.reload(in: context)
                        let published = LibraryReadStore.shared(in: context).snapshot
                        precondition(published.tracksByID[record.localID]?.artistNames == record.artistNames)
                        track.displayValue = fallback >= 2 ? published.tracksByID[record.localID] : nil
                        for data in payloads {
                            track.pendingCatalogSnapshotData = data
                            try await verifyAvailability(track)
                            comparisons += 1
                        }
                    }
                }
            }
        }
        log("PASS: \(comparisons) local/provider, relationship, whitespace, canonical and pending-payload availability comparisons")

        precondition(track.modelContext == nil && artist.modelContext == nil && album.modelContext == nil)
        precondition(track.entityRecord == nil && track.localRecord == nil)
        track.source = .qq; track.displayValue = nil; track.album = nil
        track.artists = []; track.artistNames = []; track.albumName = ""
        record.artistNames = ["Must not leak from unrelated saved record"]
        record.albumName = "Local record album"
        try context.save()
        try await LibraryReadStore.reload(in: context)
        track.pendingCatalogSnapshotData = nil
        precondition(IOSPlayerTrackDestination.hasDestinations(for: track) == false)
        precondition(IOSPlayerTrackDestination.destinations(for: track).isEmpty)
        log("PASS: detached adapters carry no persistent pointers; unrelated saved metadata creates no route")

        let a = try JSONEncoder().encode(artistOnly)
        let b = try JSONEncoder().encode(empty)
        track.pendingCatalogSnapshotData = a
        precondition(IOSPlayerTrackDestination.hasDestinations(for: track) == nil)
        let old = try await IOSPlayerPendingNavigationAvailability.decode(a)
        precondition(IOSPlayerTrackDestination.hasDestinations(for: track, pending: old) == true)
        track.pendingCatalogSnapshotData = b
        precondition(IOSPlayerTrackDestination.hasDestinations(for: track, pending: old) == nil,
                     "A same-track replacement must reject a completed old answer")
        let fresh = try await IOSPlayerPendingNavigationAvailability.decode(b)
        precondition(IOSPlayerTrackDestination.hasDestinations(for: track, pending: fresh) == false)
        track.pendingCatalogSnapshotData = a
        precondition(IOSPlayerTrackDestination.hasDestinations(for: track, pending: fresh) == nil)
        precondition(IOSPlayerTrackDestination.destinations(for: track).map(\.route) == [.catalogArtist(remoteArtist)])
        track.pendingCatalogSnapshotData = try JSONEncoder().encode(albumOnly)
        precondition(IOSPlayerTrackDestination.destinations(for: track).map(\.route) == [.catalogAlbum(remoteAlbum)])
        log("PASS: snapshot-only routes, same-ID payload replacement, stale result rejection, latest provider identity")

        track.source = .mock; track.artists = [artist]; track.album = album
        // A local menu ignores provider JSON even if it is invalid or expensive.
        track.pendingCatalogSnapshotData = Data(repeating: 120, count: 1_000_000)
        var routes = IOSPlayerTrackDestination.destinations(for: track)
        precondition(routes.map(\.route) == [.artist(artist.localID), .album(album.localID)])
        artist.name = "Renamed artist"; album.name = "Renamed album"
        routes = IOSPlayerTrackDestination.destinations(for: track)
        precondition(routes.map(\.subtitle) == ["Renamed artist", "Renamed album"])
        track.album = nil; track.artists = []
        precondition(IOSPlayerTrackDestination.hasDestinations(for: track) == false)
        track.source = .qq; track.pendingCatalogSnapshotData = nil; track.artists = [artist]
        artist.providerID = "artist-new"
        routes = IOSPlayerTrackDestination.destinations(for: track)
        // Without pending metadata, UnifiedRecordingStore's constructor turns
        // the names into display snapshots, which precede relationship routes.
        let displayArtist = MusicArtistSnapshot(source: .qq, providerID: "display:renamed artist", name: "Renamed artist")
        precondition(routes.first?.route == .catalogArtist(displayArtist),
                     "Preserve the existing snapshot-first display fallback")
        precondition(routes.first?.subtitle == "Renamed artist")
        // A valid empty snapshot selects the actual related-artist fallback.
        track.pendingCatalogSnapshotData = try JSONEncoder().encode(empty)
        routes = IOSPlayerTrackDestination.destinations(for: track)
        precondition(routes.first?.route == .catalogArtist(RelatedArtistItem.snapshot(artist)))
        artist.providerID = "artist-latest"; artist.name = "Latest artist"
        routes = IOSPlayerTrackDestination.destinations(for: track)
        precondition(routes.first?.route == .catalogArtist(MusicArtistSnapshot(
            source: .netease, providerID: "artist-latest", name: "Latest artist")))
        log("PASS: local UUIDs, relationship removal, artist/album rename and latest provider menu route")

        track.artists = []; record.artistNames = ["Canonical"]
        try context.save()
        try await LibraryReadStore.reload(in: context)
        track.displayValue = LibraryReadStore.shared(in: context).snapshot.tracksByID[record.localID]
        track.pendingCatalogSnapshotData = nil
        withObservationTracking {
            precondition(IOSPlayerTrackDestination.hasDestinations(for: track) == true)
        } onChange: {
            preconditionFailure("Availability must not observe or decode canonical provider references")
        }
        record.providerReferencesData = Data(repeating: 120, count: 1_000_000)
        log("PASS: enabled-state evaluation has no provider-reference dependency")

        let canceled = Task { try await IOSPlayerPendingNavigationAvailability.decode(a) }
        canceled.cancel()
        do {
            _ = try await canceled.value
            preconditionFailure("A canceled eligibility task must not publish")
        } catch is CancellationError { }
        log("PASS: canceled snapshot eligibility decode throws before publication")
    }

    @MainActor static func verifyAvailability(_ track: Track) async throws {
        let expected = !IOSPlayerTrackDestination.destinations(for: track).isEmpty
        let first = IOSPlayerTrackDestination.hasDestinations(for: track)
        if let first {
            precondition(first == expected, "Scalar eligibility must match the complete route builder")
        } else {
            let value = try await IOSPlayerPendingNavigationAvailability.decode(track.pendingCatalogSnapshotData!)
            precondition(IOSPlayerTrackDestination.hasDestinations(for: track, pending: value) == expected,
                         "Pending eligibility must preserve the original snapshot/fallback semantics")
        }
    }

    static func snapshot(names: [String] = [], artistSnapshots: [MusicArtistSnapshot] = [],
                         albumSnapshot: MusicAlbumSnapshot? = nil) -> MusicTrackSnapshot {
        MusicTrackSnapshot(source: .qq, catalogID: "snapshot", playbackID: "snapshot-play", title: "Snapshot",
                           artists: names, album: "", pictureID: nil, lyricID: nil, duration: 30,
                           artistSnapshots: artistSnapshots, albumSnapshot: albumSnapshot)
    }
}
