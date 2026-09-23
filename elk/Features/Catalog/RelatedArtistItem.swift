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

    static func localArtists(in tracks: [Track]) -> [RelatedArtistItem] {
        struct Accumulator {
            var artist: MusicArtistSnapshot
            var localArtist: Artist?
            var recordings = Set<String>()
        }
        var values: [String: Accumulator] = [:]
        for track in tracks {
            let models = track.artists.isEmpty ? track.album?.artist.map { [$0] } ?? [] : track.artists
            let candidates: [(MusicArtistSnapshot, Artist?)] = models.isEmpty
                ? track.artistNames.map { (fallback(name: $0, source: track.source), nil) }
                : models.map { (snapshot($0), $0) }
            for (artist, model) in candidates where !artist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let key = model?.identityRecord?.localID.uuidString ?? groupingKey(artist)
                var value = values[key] ?? Accumulator(artist: artist, localArtist: model)
                value.recordings.insert(track.libraryIdentity)
                values[key] = value
            }
        }
        return sorted(values.map { key, value in
            let route: Route
            if value.artist.source == .mock, let local = value.localArtist {
                route = .artist(local.localID)
            } else {
                // Opening an imported provider artist must load their catalogue,
                // not just the few tracks imported into the local library.
                route = .catalogArtist(value.artist)
            }
            return RelatedArtistItem(id: key, artist: value.artist, appearanceCount: value.recordings.count, route: route)
        })
    }

    static func catalogArtists(in tracks: [MusicTrackSnapshot]) -> [RelatedArtistItem] {
        let recordings = UnifiedCatalogIdentity.tracks(tracks)
        let artists = UnifiedCatalogIdentity.artists(recordings.flatMap(\.artistSnapshots), recordings: recordings)
        var values: [String: (artist: MusicArtistSnapshot, count: Int)] = [:]
        for artist in artists {
            let key = groupingKey(artist)
            guard values[key] == nil else { continue }
            let count = recordings.filter { track in
                track.artistSnapshots.contains { $0.matches(artist) }
            }.count
            values[key] = (artist, count)
        }
        return sorted(values.map { key, value in
            RelatedArtistItem(id: key, artist: value.artist, appearanceCount: value.count, route: .catalogArtist(value.artist))
        })
    }

    static func catalogCollaborators(in tracks: [MusicTrackSnapshot], excluding artist: MusicArtistSnapshot) -> [RelatedArtistItem] {
        catalogArtists(in: tracks).filter { !$0.artist.matches(artist) }
    }

    static func snapshot(_ artist: Artist) -> MusicArtistSnapshot {
        var snapshot = MusicArtistSnapshot(source: artist.source, providerID: artist.providerID, name: artist.name, artworkURL: artist.artworkURL)
        if !snapshot.hasProviderIdentity {
            return fallback(name: artist.name, source: artist.source, artworkURL: artist.artworkURL)
        }
        snapshot.alternateIDs = artist.identityRecord?.providerReferencesData.flatMap {
            try? JSONDecoder().decode([CatalogEntityID].self, from: $0)
        }
        return snapshot
    }

    private static func fallback(name: String, source: CatalogSource, artworkURL: String? = nil) -> MusicArtistSnapshot {
        MusicArtistSnapshot(source: source, providerID: "display:\(MusicDisplayText.normalized(name))", name: name, artworkURL: artworkURL)
    }

    private static func groupingKey(_ artist: MusicArtistSnapshot) -> String {
        artist.hasProviderIdentity
            ? UnifiedCatalogIdentity.key(artist.id)
            : "\(artist.source.rawValue):display:\(MusicDisplayText.normalized(artist.name))"
    }

    private static func sorted(_ artists: [RelatedArtistItem]) -> [RelatedArtistItem] {
        artists.sorted {
            if $0.appearanceCount != $1.appearanceCount { return $0.appearanceCount > $1.appearanceCount }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}
