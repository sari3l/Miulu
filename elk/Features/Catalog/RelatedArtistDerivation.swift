import Foundation

/// Only immutable provider/text data crosses into the background derivation.
nonisolated struct RelatedArtistValue: Sendable {
    let id: String
    let artist: MusicArtistSnapshot
    let appearanceCount: Int
    var localArtistID: UUID? = nil

    static func catalog(in tracks: [MusicTrackSnapshot]) -> [Self] {
        let recordings = UnifiedCatalogIdentity.tracks(tracks)
        let artists = UnifiedCatalogIdentity.artists(recordings.flatMap(\.artistSnapshots), recordings: recordings)
        var values: [String: Self] = [:]
        for artist in artists {
            guard !Task.isCancelled else { return [] }
            let key = groupingKey(artist)
            guard values[key] == nil else { continue }
            let count = recordings.filter { track in
                track.artistSnapshots.contains { $0.matches(artist) }
            }.count
            values[key] = Self(id: key, artist: artist, appearanceCount: count)
        }
        return sorted(Array(values.values))
    }

    static func fallback(name: String, source: CatalogSource, artworkURL: String? = nil) -> MusicArtistSnapshot {
        MusicArtistSnapshot(source: source, providerID: "display:\(MusicDisplayText.normalized(name))", name: name, artworkURL: artworkURL)
    }

    static func groupingKey(_ artist: MusicArtistSnapshot) -> String {
        artist.hasProviderIdentity ? UnifiedCatalogIdentity.key(artist.id)
            : "\(artist.source.rawValue):display:\(MusicDisplayText.normalized(artist.name))"
    }

    static func sorted(_ values: [Self]) -> [Self] {
        values.sorted {
            if $0.appearanceCount != $1.appearanceCount { return $0.appearanceCount > $1.appearanceCount }
            let order = $0.artist.displayName.localizedStandardCompare($1.artist.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

nonisolated struct LocalRelatedArtistInput: Sendable {
    struct ArtistValue: Sendable {
        let canonicalID: String?
        let localID: UUID?
        let source: CatalogSource
        let providerID: String
        let name: String
        let artwork: String?
        let references: [CatalogEntityID]?

        func snapshot() -> MusicArtistSnapshot {
            var value = MusicArtistSnapshot(source: source, providerID: providerID, name: name, artworkURL: artwork)
            if !value.hasProviderIdentity { return RelatedArtistValue.fallback(name: name, source: source, artworkURL: artwork) }
            value.alternateIDs = references
            return value
        }
    }
    struct Recording: Sendable {
        let id: String
        let artists: [String]
    }
    var artists: [String: ArtistValue] = [:]
    var recordings: [Recording] = []

    func resolve(order: [Int]? = nil) -> [RelatedArtistValue] {
        // A repeated artist's JSON is decoded once for the committed snapshot.
        let snapshots = artists.mapValues { $0.snapshot() }
        var values: [String: (artist: MusicArtistSnapshot, localID: UUID?, recordings: Set<String>)] = [:]
        for index in order ?? Array(recordings.indices) {
            guard !Task.isCancelled else { return [] }
            let recording = recordings[index]
            for artistID in recording.artists {
                guard let raw = artists[artistID], let artist = snapshots[artistID],
                      !artist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let key = raw.canonicalID ?? RelatedArtistValue.groupingKey(artist)
                var value = values[key] ?? (artist, raw.localID, [])
                value.recordings.insert(recording.id)
                values[key] = value
            }
        }
        return RelatedArtistValue.sorted(values.map { key, value in
            .init(id: key, artist: value.artist, appearanceCount: value.recordings.count,
                  localArtistID: value.artist.source == .mock ? value.localID : nil)
        })
    }
}

/// Used inside the owning presentation's observation/budget boundary. Model
/// properties are captured here; JSON decode, grouping and sorting stay pure.
@MainActor struct LocalRelatedArtistCapture {
    private(set) var input = LocalRelatedArtistInput()

    mutating func append(_ track: Track) {
        let models = track.artists.isEmpty ? track.album?.artist.map { [$0] } ?? [] : track.artists
        var ids: [String] = []
        if models.isEmpty {
            for name in track.artistNames {
                let id = "fallback:\(track.sourceRaw):\(name)"
                if input.artists[id] == nil {
                    input.artists[id] = .init(canonicalID: nil, localID: nil, source: track.source,
                        providerID: "", name: name, artwork: nil, references: nil)
                }
                ids.append(id)
            }
        } else { ids = artistIDs(models) }
        input.recordings.append(.init(id: track.libraryIdentity, artists: ids))
    }

    mutating func artistIDs(_ models: [Artist]) -> [String] {
        models.map { model in
            let canonicalID = model.displayValue?.localID.uuidString
            // Canonical projections share their record UUID. Distinct legacy
            // models may share provider/canonical IDs but have different display
            // metadata; keep those inputs distinct until playlist-order grouping.
            let id = "\(model.localID.uuidString):\(model.sourceRaw):\(model.providerID)"
            if input.artists[id] == nil {
                input.artists[id] = .init(canonicalID: canonicalID, localID: model.localID,
                    source: model.source, providerID: model.providerID, name: model.name,
                    artwork: model.artworkURL, references: model.displayValue?.providerIDs)
            }
            return id
        }
    }
}

/// Provider decoding for collaboration seeds also runs after model capture.
nonisolated struct LocalRelatedTrackSeed: Sendable {
    let value: MusicTrackSnapshot
    let artistIDs: [String]

    @MainActor init(_ track: Track, artistIDs: [String]) {
        self.artistIDs = artistIDs
        if let record = track.displayValue {
            // Preserve the selected endpoint, album and alternate identities.
            // Reconstructing a generic album here loses its real provider route.
            value = record.catalogSnapshot(reference: track.providerReference,
                artists: track.artists.compactMap(\.displayValue), album: track.album?.displayValue)
        } else {
            var snapshot = MusicTrackSnapshot(source: track.source, catalogID: track.providerID, playbackID: track.playbackID,
                providerType: track.providerType, title: track.name,
                artists: track.artistNames.isEmpty ? track.artists.map(\.name) : track.artistNames,
                album: track.albumName, pictureID: track.pictureID, lyricID: track.lyricID, duration: track.duration)
            snapshot.alternateProviders = []
            value = snapshot
        }
    }

    func resolve(artists: [MusicArtistSnapshot]) -> MusicTrackSnapshot {
        var result = value
        result.artistSnapshots = artists
        return result
    }
}
