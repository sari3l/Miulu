import Foundation

/// Related cards keep the same provider mappings as their destination. Display
/// names never double as real endpoint IDs.
struct RelatedArtistItem: Identifiable {
    let id: String
    let artist: MusicArtistSnapshot
    let appearanceCount: Int
    let route: Route

    var name: String { artist.displayName }
    var artworkURL: String? { artist.artworkURL }
    var artworkSeed: String { id }

    init(id: String, artist: MusicArtistSnapshot, appearanceCount: Int, route: Route) {
        self.id = id; self.artist = artist; self.appearanceCount = appearanceCount; self.route = route
    }

    init(_ value: RelatedArtistValue) {
        self.init(id: value.id, artist: value.artist, appearanceCount: value.appearanceCount,
                  route: value.localArtistID.map(Route.artist) ?? .catalogArtist(value.artist))
    }

    @MainActor static func localArtists(in tracks: [Track]) -> [RelatedArtistItem] {
        var capture = LocalRelatedArtistCapture()
        for track in tracks { capture.append(track) }
        return capture.input.resolve().map(Self.init)
    }

    @MainActor static func catalogArtists(in tracks: [MusicTrackSnapshot]) -> [RelatedArtistItem] {
        RelatedArtistValue.catalog(in: tracks).map(Self.init)
    }

    @MainActor static func catalogCollaborators(in tracks: [MusicTrackSnapshot], excluding artist: MusicArtistSnapshot) -> [RelatedArtistItem] {
        catalogArtists(in: tracks).filter { !$0.artist.matches(artist) }
    }

    static func snapshot(_ artist: Artist) -> MusicArtistSnapshot {
        var snapshot = MusicArtistSnapshot(source: artist.source, providerID: artist.providerID, name: artist.name, artworkURL: artist.artworkURL)
        if !snapshot.hasProviderIdentity {
            return fallback(name: artist.name, source: artist.source, artworkURL: artist.artworkURL)
        }
        snapshot.alternateIDs = artist.displayValue?.providerIDs
        return snapshot
    }

    private static func fallback(name: String, source: CatalogSource, artworkURL: String? = nil) -> MusicArtistSnapshot {
        MusicArtistSnapshot(source: source, providerID: "display:\(MusicDisplayText.normalized(name))", name: name, artworkURL: artworkURL)
    }
}
