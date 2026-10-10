import Foundation

extension HomeArtistProfile {
    nonisolated static func snapshot(recent: [LibraryEntryValue], favoriteArtists: [LibraryArtistValue],
                                    tracks: [LibraryTrackValue], albums: [LibraryAlbumValue],
                                    library: LibraryReadSnapshot, now: Date = Date()) -> Self {
        var builder = ProfileBuilder(library: library)
        for entry in recent { builder.add(entry) }
        for artist in favoriteArtists { builder.addFavorite(artist, weight: 8) }
        for track in tracks where track.isFavorite { builder.addFavorite(track) }
        for album in albums where album.isFavorite { builder.addFavorite(album) }
        return Self(interests: ranked(builder.signals, at: now), heardAlbumIDs: builder.heard)
    }

    /// The complete input is a read revision of values, safe across a database commit.
    nonisolated static func snapshotAsync(recent: [LibraryEntryValue], favoriteArtists: [LibraryArtistValue],
                                         favoriteEntries: [LibraryEntryValue], albums: [LibraryAlbumValue],
                                         library: LibraryReadSnapshot, now: Date = Date()) async throws -> Self {
        try Task.checkCancellation()
        let work = Task.detached(priority: .utility) {
            var builder = ProfileBuilder(library: library)
            for entry in recent { try Task.checkCancellation(); builder.add(entry) }
            for artist in favoriteArtists { try Task.checkCancellation(); builder.addFavorite(artist, weight: 8) }
            var seen = Set<UUID>()
            for entry in favoriteEntries {
                try Task.checkCancellation()
                if let id = entry.recordingID.flatMap({ library.resolve(.track, id: $0) }),
                   seen.insert(id).inserted, let record = library.tracksByID[id], record.isFavorite {
                    builder.addFavorite(record)
                }
            }
            for album in albums where album.isFavorite { try Task.checkCancellation(); builder.addFavorite(album) }
            return Self(interests: ranked(builder.signals, at: now), heardAlbumIDs: builder.heard)
        }
        let value = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        return value
    }
}

private nonisolated struct ProfileBuilder {
    let library: LibraryReadSnapshot
    var signals: [HomeArtistInterest] = []
    var heard = Set<CatalogEntityID>()
    private var artists: [UUID: MusicArtistSnapshot] = [:]
    private var missingArtists = Set<UUID>()

    init(library: LibraryReadSnapshot) { self.library = library }

    mutating func snapshot(_ artist: LibraryArtistValue) -> MusicArtistSnapshot? {
        if let cached = artists[artist.localID] { return cached }
        guard !missingArtists.contains(artist.localID) else { return nil }
        let ids = artist.providerIDs.filter(MusicArtistSnapshot.isProviderIdentity)
        guard let first = ids.first else { missingArtists.insert(artist.localID); return nil }
        var value = MusicArtistSnapshot(source: first.source, providerID: first.providerID,
                                       name: artist.name, artworkURL: artworkURL(artist))
        value.alternateIDs = Array(ids.dropFirst())
        artists[artist.localID] = value
        return value
    }

    private func artworkURL(_ artist: LibraryArtistValue) -> String? {
        if let artwork = artist.artworkURL { return artwork }
        guard let primary = artist.providerIDs.first, primary.source == .qq else { return nil }
        let singerMID = primary.providerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard singerMID.unicodeScalars.count == 14,
              singerMID.unicodeScalars.allSatisfy({
                  (65...90).contains($0.value) || (97...122).contains($0.value) || (48...57).contains($0.value)
              }) else { return nil }
        return "https://y.gtimg.cn/music/photo_new/T001R300x300M000\(singerMID).jpg?max_age=2592000"
    }

    mutating func add(_ entry: LibraryEntryValue) {
        guard let date = entry.lastPlayedAt,
              let id = entry.recordingID.flatMap({ library.resolve(.track, id: $0) }),
              let record = library.tracksByID[id] else { return }
        if let albumID = record.albumID, let album = library.albumsByID[albumID] {
            heard.formUnion(album.providerIDs)
        }
        for artistID in record.artistIDs {
            if let artist = library.artistsByID[artistID], let value = snapshot(artist) {
                signals.append(HomeArtistInterest(artist: value, playCount: max(1, entry.recentPlayCount), lastPlayedAt: date))
            }
        }
    }

    mutating func addFavorite(_ artist: LibraryArtistValue, weight: Int) {
        if let value = snapshot(artist) { signals.append(HomeArtistInterest(artist: value, favoriteWeight: weight)) }
    }
    mutating func addFavorite(_ track: LibraryTrackValue) {
        for id in track.artistIDs {
            if let artist = library.artistsByID[id] { addFavorite(artist, weight: 2) }
        }
    }
    mutating func addFavorite(_ album: LibraryAlbumValue) {
        if let id = album.artistID, let artist = library.artistsByID[id] { addFavorite(artist, weight: 4) }
    }
}
