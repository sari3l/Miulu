import Foundation

nonisolated struct ArtistCollaborator: Identifiable, Equatable, Sendable {
    let artist: MusicArtistSnapshot
    let recordingCount: Int
    var id: CatalogEntityID { artist.id }
}

/// An undirected graph represented as artist—recording—artist links. A shared
/// recording is stored once, even with many credits or several provider IDs.
/// Merely appearing in an artist's search results is not collaboration evidence.
nonisolated struct ArtistCollaborationGraph: Codable, Equatable, Sendable {
    private(set) var artists: [MusicArtistSnapshot] = []
    private(set) var recordings: [Recording] = []

    mutating func trim(to limit: Int) {
        if recordings.count > limit { recordings.removeFirst(recordings.count - max(0, limit)) }
        let retained = Set(recordings.flatMap(\.artistIDs))
        artists.removeAll { !retained.contains($0.id) }
    }

    struct Recording: Codable, Equatable, Sendable {
        let title: String
        let credits: [String]
        let album: String
        let references: [CatalogTrackReference]
        let artistIDs: [CatalogEntityID]

        init(_ track: MusicTrackSnapshot, artistIDs: [CatalogEntityID]) {
            title = track.title
            credits = track.artists
            album = track.album
            references = track.providerReferences
            self.artistIDs = artistIDs
        }

        func snapshot(artists: [CatalogEntityID: MusicArtistSnapshot]) -> MusicTrackSnapshot? {
            guard let primary = references.first else { return nil }
            var track = MusicTrackSnapshot(
                source: primary.id.source, catalogID: primary.id.providerID,
                playbackID: primary.playbackID, providerType: primary.providerType,
                title: title, artists: credits, album: album, pictureID: nil,
                lyricID: nil, duration: primary.duration,
                artistSnapshots: artistIDs.compactMap { artists[$0] }
            )
            track.alternateProviders = references
            return track
        }
    }

    mutating func record(_ tracks: [MusicTrackSnapshot]) {
        let incoming = tracks.compactMap { track -> MusicTrackSnapshot? in
            var track = track
            track.artistSnapshots = track.artistSnapshots.filter(\.hasProviderIdentity)
            return Set(track.artistSnapshots.map(\.id)).count > 1 ? track : nil
        }
        guard !incoming.isEmpty else { return }
        let oldArtists = Dictionary(artists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let evidence = recordings.compactMap { $0.snapshot(artists: oldArtists) } + incoming
        let groups = UnifiedCatalogIdentity.recordingGroups(evidence)
        var merged = UnifiedCatalogIdentity.tracks(evidence)
        for index in merged.indices {
            // A later response for the same recording may fill missing credits.
            // Preserve those IDs as well as aliases established by the merger.
            merged[index].artistSnapshots += groups[index].flatMap { evidence[$0].artistSnapshots }
        }
        artists = Self.unifiedArtists(artists + incoming.flatMap(\.artistSnapshots) + merged.flatMap(\.artistSnapshots))
        let identities = Dictionary(artists.flatMap { artist in artist.providerIDs.map { ($0, artist.id) } },
                                    uniquingKeysWith: { first, _ in first })
        recordings = merged.compactMap { track in
            let ids = Set(track.artistSnapshots.compactMap { identities[$0.id] })
                .sorted { UnifiedCatalogIdentity.key($0) < UnifiedCatalogIdentity.key($1) }
            return ids.count > 1 ? Recording(track, artistIDs: ids) : nil
        }
    }

    func collaborators(of artist: MusicArtistSnapshot) -> [ArtistCollaborator] {
        let requestedIDs = Set(artist.providerIDs.filter(MusicArtistSnapshot.isProviderIdentity))
        let roots = Set(artists.filter { !requestedIDs.isDisjoint(with: $0.providerIDs) }.map(\.id))
        guard !roots.isEmpty else { return [] }
        var counts: [CatalogEntityID: Int] = [:]
        for recording in recordings where !roots.isDisjoint(with: recording.artistIDs) {
            for id in recording.artistIDs where !roots.contains(id) { counts[id, default: 0] += 1 }
        }
        return artists.compactMap { artist in
            counts[artist.id].map { ArtistCollaborator(artist: artist, recordingCount: $0) }
        }.sorted {
            if $0.recordingCount != $1.recordingCount { return $0.recordingCount > $1.recordingCount }
            let order = $0.artist.displayName.localizedStandardCompare($1.artist.displayName)
            return order == .orderedSame
                ? UnifiedCatalogIdentity.key($0.id) < UnifiedCatalogIdentity.key($1.id)
                : order == .orderedAscending
        }
    }

    func identity(for artist: MusicArtistSnapshot) -> MusicArtistSnapshot? {
        artists.first { $0.matches(artist) }
    }

    /// Union explicit endpoint mappings transitively; identical names alone do
    /// not link nodes. Keep richer artwork when later evidence fills it in.
    private static func unifiedArtists(_ values: [MusicArtistSnapshot]) -> [MusicArtistSnapshot] {
        var parents: [CatalogEntityID: CatalogEntityID] = [:]
        func root(_ id: CatalogEntityID) -> CatalogEntityID {
            var result = id
            while let parent = parents[result], parent != result { result = parent }
            return result
        }
        for artist in values {
            let ids = artist.providerIDs.filter(MusicArtistSnapshot.isProviderIdentity)
            guard let first = ids.first else { continue }
            for id in ids { parents[root(id)] = root(first) }
        }
        var groups: [CatalogEntityID: MusicArtistSnapshot] = [:]
        var order: [CatalogEntityID] = []
        for artist in values where artist.hasProviderIdentity {
            let key = root(artist.id)
            var result = groups[key] ?? artist
            if groups[key] == nil { order.append(key) }
            if result.artworkURL == nil, artist.artworkURL != nil {
                let mappings = result.providerIDs
                result = MusicArtistSnapshot(source: result.source, providerID: result.providerID,
                                             name: result.name, artworkURL: artist.artworkURL)
                result.alternateIDs = mappings
            }
            result.alternateIDs = Array(Set(result.providerIDs + artist.providerIDs))
                .filter(MusicArtistSnapshot.isProviderIdentity)
                .sorted { UnifiedCatalogIdentity.key($0) < UnifiedCatalogIdentity.key($1) }
            groups[key] = result
        }
        return order.compactMap { groups[$0] }
    }
}
