import Foundation

extension HomeArtistProfile {
    @MainActor static func snapshot(recent: [PlaylistEntry], favoriteArtists: [LocalArtistRecord],
                                    tracks: [LocalTrackRecord], albums: [LocalAlbumRecord], now: Date = Date()) -> Self {
        var signals: [HomeArtistInterest] = []
        var heard = Set<CatalogEntityID>()
        func snapshot(_ artist: LocalArtistRecord) -> MusicArtistSnapshot? {
            let ids = artist.providerIDs.filter(MusicArtistSnapshot.isProviderIdentity)
            guard let first = ids.first else { return nil }
            var value = MusicArtistSnapshot(source: first.source, providerID: first.providerID,
                                           name: artist.name, artworkURL: artist.projection().artworkURL)
            value.alternateIDs = Array(ids.dropFirst())
            return value
        }
        for entry in recent {
            guard let date = entry.lastPlayedAt else { continue }
            if let record = entry.record {
                heard.formUnion(record.album?.providerIDs ?? [])
                for artist in record.artists {
                    if let value = snapshot(artist) {
                        signals.append(HomeArtistInterest(artist: value, playCount: max(1, entry.recentPlayCount), lastPlayedAt: date))
                    }
                }
            } else if let track = entry.track {
                if let album = track.album { heard.insert(CatalogEntityID(source: album.source, kind: .album, providerID: album.providerID)) }
                for artist in track.artists {
                    let value = artist.identityRecord.flatMap(snapshot) ?? MusicArtistSnapshot(
                        source: artist.source, providerID: artist.providerID, name: artist.name, artworkURL: artist.artworkURL)
                    signals.append(HomeArtistInterest(artist: value, playCount: max(1, entry.recentPlayCount), lastPlayedAt: date))
                }
            }
        }
        for artist in favoriteArtists {
            if let value = snapshot(artist) { signals.append(HomeArtistInterest(artist: value, favoriteWeight: 8)) }
        }
        for track in tracks where track.isFavorite {
            for artist in track.artists {
                if let value = snapshot(artist) { signals.append(HomeArtistInterest(artist: value, favoriteWeight: 2)) }
            }
        }
        for album in albums where album.isFavorite {
            if let artist = album.artist, let value = snapshot(artist) {
                signals.append(HomeArtistInterest(artist: value, favoriteWeight: 4))
            }
        }
        return Self(interests: ranked(signals, at: now), heardAlbumIDs: heard)
    }
}
