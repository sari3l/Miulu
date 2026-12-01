import Foundation
import SwiftData

/// Small commands declare their read impact explicitly. Anything outside the
/// declared contract keeps the same private writer and takes a full snapshot.
nonisolated enum LibraryReadUpdateScope: Sendable {
    case full
    case playlistHeader(UUID)
    case canonicalFavorite(LibraryIdentityKind, UUID)
    case systemCollection(PlaylistKind)
}


nonisolated enum LibraryIdentityKind: String, Codable, Hashable, Sendable {
    case track, album, artist, playlist, entry, genre
}
nonisolated struct LibraryIdentityAliasValue: Hashable, Codable, Sendable {
    let kind: LibraryIdentityKind
    let retiredID: UUID
    let survivorID: UUID
}

/// Immutable, store-independent read graph. Its previous revision remains safe
/// to render while a writer physically deletes or consolidates database objects.
nonisolated struct LibraryReadSnapshot: Sendable {
    let revision: UUID
    let savedLibraryContentSignature: Int
    let savedLibraryStatisticsSignature: Int
    let tracks: [LibraryTrackValue]
    let albums: [LibraryAlbumValue]
    let artists: [LibraryArtistValue]
    let playlists: [LibraryPlaylistValue]
    let entries: [LibraryEntryValue]
    let genres: [LibraryGenreValue]
    let aliases: [LibraryIdentityAliasValue]
    let tracksByID: [UUID: LibraryTrackValue]
    let trackIDsBySourceIdentity: [String: UUID]
    let albumsByID: [UUID: LibraryAlbumValue]
    let artistsByID: [UUID: LibraryArtistValue]
    let playlistsByID: [UUID: LibraryPlaylistValue]
    let entriesByID: [UUID: LibraryEntryValue]
    let genresByID: [UUID: LibraryGenreValue]
    let playlistIDsByRecordingID: [UUID: Set<UUID>]
    let playlistIDsByProviderSearchID: [String: Set<UUID>]
    let playlistCardSignatures: [UUID: Int]
    let playlistsByName: [LibraryPlaylistValue]
    let tracksByAddedAt: [LibraryTrackValue]
    let recentEntries: [LibraryEntryValue]
    let favoriteEntries: [LibraryEntryValue]
    let favoriteAlbums: [LibraryAlbumValue]
    let favoriteArtists: [LibraryArtistValue]
    private let aliasesByKind: [LibraryIdentityKind: [UUID: UUID]]

    init(revision: UUID = UUID(), tracks: [LibraryTrackValue] = [], albums: [LibraryAlbumValue] = [],
         artists: [LibraryArtistValue] = [], playlists: [LibraryPlaylistValue] = [],
         entries: [LibraryEntryValue] = [], genres: [LibraryGenreValue] = [], aliases: [LibraryIdentityAliasValue] = []) {
        self.revision = revision
        self.tracks = tracks; self.albums = albums; self.artists = artists
        self.playlists = playlists; self.entries = entries; self.genres = genres; self.aliases = aliases
        let signatures = Self.savedSignatures(tracks: tracks, albums: albums, artists: artists,
                                              playlists: playlists, entries: entries, aliases: aliases)
        savedLibraryContentSignature = signatures.0
        savedLibraryStatisticsSignature = signatures.1
        tracksByID = Dictionary(tracks.map { ($0.localID, $0) }, uniquingKeysWith: { _, last in last })
        var sourceTracks: [String: UUID] = [:]
        for track in tracks {
            for reference in track.providerReferences {
                sourceTracks["\(reference.id.source.rawValue):\(reference.playbackID)"] = track.localID
            }
        }
        trackIDsBySourceIdentity = sourceTracks
        albumsByID = Dictionary(albums.map { ($0.localID, $0) }, uniquingKeysWith: { _, last in last })
        artistsByID = Dictionary(artists.map { ($0.localID, $0) }, uniquingKeysWith: { _, last in last })
        playlistsByID = Dictionary(playlists.map { ($0.localID, $0) }, uniquingKeysWith: { _, last in last })
        entriesByID = Dictionary(entries.map { ($0.localID, $0) }, uniquingKeysWith: { _, last in last })
        genresByID = Dictionary(genres.map { ($0.localID, $0) }, uniquingKeysWith: { _, last in last })
        var redirects: [LibraryIdentityKind: [UUID: UUID]] = [:]
        for alias in aliases { redirects[alias.kind, default: [:]][alias.retiredID] = alias.survivorID }
        aliasesByKind = redirects
        var recordingMemberships: [UUID: Set<UUID>] = [:]
        var endpointMemberships: [String: Set<UUID>] = [:]
        for entry in entries {
            guard let playlistID = entry.playlistID, playlistsByID[playlistID] != nil else { continue }
            if var id = entry.recordingID {
                var visited = Set<UUID>()
                while let next = redirects[.track]?[id], visited.insert(id).inserted { id = next }
                if tracksByID[id] != nil { recordingMemberships[id, default: []].insert(playlistID) }
            }
            if let reference = entry.providerReference { endpointMemberships[reference.searchID, default: []].insert(playlistID) }
        }
        playlistIDsByRecordingID = recordingMemberships
        playlistIDsByProviderSearchID = endpointMemberships
        var cardSignatures: [UUID: Int] = [:]
        for playlist in playlists {
            var hash = Hasher()
            hash.combine(playlist)
            for id in playlist.entryIDs {
                guard let entry = entriesByID[id] else { continue }
                hash.combine(entry.localID); hash.combine(entry.position); hash.combine(entry.addedAt)
                hash.combine(entry.recordingID); hash.combine(entry.providerReference)
                if let recordingID = entry.recordingID, let track = tracksByID[recordingID] {
                    var artwork = track.artworkURL
                    if artwork == nil, let albumID = track.albumID { artwork = albumsByID[albumID]?.artworkURL }
                    hash.combine(artwork)
                }
            }
            cardSignatures[playlist.localID] = hash.finalize()
        }
        playlistCardSignatures = cardSignatures
        playlistsByName = playlists.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        tracksByAddedAt = tracks.sorted { $0.addedAt > $1.addedAt }
        let recentIDs = Set(playlists.filter { $0.kind == .recentlyPlayed }.map(\.localID))
        let favoriteIDs = Set(playlists.filter { $0.ownership == .local && $0.kind == .favorites }.map(\.localID))
        recentEntries = entries.filter { $0.playlistID.map(recentIDs.contains) ?? false }.sorted {
            let lhs = $0.lastPlayedAt ?? $0.addedAt, rhs = $1.lastPlayedAt ?? $1.addedAt
            return lhs == rhs ? $0.position < $1.position : lhs > rhs
        }
        favoriteEntries = entries.filter { $0.playlistID.map(favoriteIDs.contains) ?? false }.sorted { $0.position < $1.position }
        favoriteAlbums = albums.filter(\.isFavorite).sorted { $0.addedAt > $1.addedAt }
        favoriteArtists = artists.filter(\.isFavorite).sorted { $0.addedAt > $1.addedAt }
    }

    /// Excludes recent-only membership and counters, so a playback event cannot
    /// invalidate every saved-library display projection. Work stays in capture.
    private static func savedSignatures(tracks: [LibraryTrackValue], albums: [LibraryAlbumValue],
                                        artists: [LibraryArtistValue], playlists: [LibraryPlaylistValue],
                                        entries: [LibraryEntryValue], aliases: [LibraryIdentityAliasValue]) -> (Int, Int) {
        let savedPlaylists = playlists.filter { $0.kind == .playlist || $0.kind == .favorites }
        let playlistIDs = Set(savedPlaylists.map(\.localID))
        let savedEntries = entries.filter { $0.playlistID.map(playlistIDs.contains) ?? false }
        var redirects: [LibraryIdentityKind: [UUID: UUID]] = [:]
        for value in aliases { redirects[value.kind, default: [:]][value.retiredID] = value.survivorID }
        func terminal(_ kind: LibraryIdentityKind, _ id: UUID) -> UUID? {
            var current = id, visited = Set<UUID>()
            while let next = redirects[kind]?[current] {
                guard visited.insert(current).inserted else { return nil }
                current = next
            }
            return current
        }
        let trackIDs = Set(savedEntries.compactMap { $0.recordingID.flatMap { terminal(.track, $0) } })
        let savedTracks = tracks.filter { $0.isInLibrary || trackIDs.contains($0.localID) }.sorted { $0.localID.uuidString < $1.localID.uuidString }
        let albumIDs = Set(savedTracks.compactMap { $0.albumID.flatMap { terminal(.album, $0) } })
        let savedAlbums = albums.filter { albumIDs.contains($0.localID) || $0.matchKey.hasPrefix("library-group:") }.sorted { $0.localID.uuidString < $1.localID.uuidString }
        let artistIDs = Set((savedTracks.flatMap(\.artistIDs) + savedAlbums.compactMap(\.artistID)).compactMap { terminal(.artist, $0) })
        let savedArtists = artists.filter { artistIDs.contains($0.localID) }.sorted { $0.localID.uuidString < $1.localID.uuidString }
        var content = Hasher(), statistics = Hasher()
        for value in savedPlaylists.sorted(by: { $0.localID.uuidString < $1.localID.uuidString }) {
            content.combine(value.localID); content.combine(value.kind); content.combine(value.ownership)
        }
        for value in savedEntries.sorted(by: { $0.localID.uuidString < $1.localID.uuidString }) {
            content.combine(value.localID); content.combine(value.playlistID); content.combine(value.recordingID)
            content.combine(value.providerReference); content.combine(value.position); content.combine(value.addedAt)
        }
        for value in savedTracks {
            content.combine(value.localID); content.combine(value.matchKey); content.combine(value.title)
            content.combine(value.artistNames); content.combine(value.albumName); content.combine(value.duration)
            content.combine(value.trackNumber); content.combine(value.discNumber); content.combine(value.genreName)
            content.combine(value.addedAt); content.combine(value.metadataSourceRaw); content.combine(value.localStreamURL)
            content.combine(value.embeddedLyrics); content.combine(value.embeddedTranslation); content.combine(value.artworkURL)
            content.combine(value.albumID); content.combine(value.artistIDs); content.combine(value.providerReferences)
            content.combine(value.isFavorite); content.combine(value.isInLibrary)
            statistics.combine(value.localID); statistics.combine(value.playCount)
        }
        for value in savedAlbums {
            content.combine(value.localID); content.combine(value.matchKey); content.combine(value.title)
            content.combine(value.releaseDate); content.combine(value.genreName); content.combine(value.addedAt)
            content.combine(value.metadataSourceRaw); content.combine(value.artistID); content.combine(value.isFavorite)
            content.combine(value.isInLibrary); content.combine(value.providerIDs); content.combine(value.artworkURL)
        }
        for value in savedArtists {
            content.combine(value.localID); content.combine(value.matchKey); content.combine(value.name); content.combine(value.bio)
            content.combine(value.addedAt); content.combine(value.metadataSourceRaw); content.combine(value.isFavorite)
            content.combine(value.isInLibrary); content.combine(value.providerIDs); content.combine(value.artworkURL)
        }
        for value in aliases.sorted(by: { ($0.kind.rawValue, $0.retiredID.uuidString) < ($1.kind.rawValue, $1.retiredID.uuidString) }) {
            let relevant: Bool
            switch value.kind {
            case .track: relevant = terminal(.track, value.retiredID).map(trackIDs.contains) ?? false
            case .album: relevant = terminal(.album, value.retiredID).map(albumIDs.contains) ?? false
            case .artist: relevant = terminal(.artist, value.retiredID).map(artistIDs.contains) ?? false
            default: relevant = false
            }
            if relevant { content.combine(value) }
        }
        return (content.finalize(), statistics.finalize())
    }

    static let empty = LibraryReadSnapshot()

    func resolve(_ kind: LibraryIdentityKind, id: UUID) -> UUID? {
        var current = id
        var visited = Set<UUID>()
        while let next = aliasesByKind[kind]?[current] {
            guard visited.insert(current).inserted else { return nil }
            current = next
        }
        switch kind {
        case .track: return tracksByID[current] == nil ? nil : current
        case .album: return albumsByID[current] == nil ? nil : current
        case .artist: return artistsByID[current] == nil ? nil : current
        case .playlist: return playlistsByID[current] == nil ? nil : current
        case .entry: return entriesByID[current] == nil ? nil : current
        case .genre: return genresByID[current] == nil ? nil : current
        }
    }

    @MainActor func displayTrack(id: UUID, reference: CatalogTrackReference? = nil) -> Track? {
        resolve(.track, id: id).flatMap { tracksByID[$0] }?.projection(in: self, reference: reference)
    }
    @MainActor func displayAlbum(id: UUID, source: CatalogSource? = nil, includeTracks: Bool = false) -> Album? {
        resolve(.album, id: id).flatMap { albumsByID[$0] }?.projection(in: self, source: source, includeTracks: includeTracks)
    }
    @MainActor func displayArtist(id: UUID, source: CatalogSource? = nil, includeContent: Bool = false) -> Artist? {
        resolve(.artist, id: id).flatMap { artistsByID[$0] }?.projection(in: self, source: source, includeContent: includeContent)
    }

    /// Called on the owning private writer/read actor, never on a view's body.
    /// Pending deletions and invisible staging rows cannot enter the publication.
    static func capture(in context: ModelContext) throws -> LibraryReadSnapshot {
        // Keep a bounded set of bulk fetches alive through DTO construction.
        // Otherwise each inverse access can fault the same graph again after
        // the preceding map has released its temporary persistent objects.
        var trackFetch = FetchDescriptor<LocalTrackRecord>()
        trackFetch.relationshipKeyPathsForPrefetching = [\.album, \.artists, \.entries]
        let trackModels = try context.fetch(trackFetch).filter { !$0.isDeleted }
        var entryFetch = FetchDescriptor<PlaylistEntry>()
        entryFetch.relationshipKeyPathsForPrefetching = [\.record, \.playlist, \.track]
        let entryModels = try context.fetch(entryFetch).filter { !$0.isDeleted && $0.playlist.map { !$0.isDeleted } == true }
        var albumFetch = FetchDescriptor<LocalAlbumRecord>()
        albumFetch.relationshipKeyPathsForPrefetching = [\.artist, \.tracks]
        let albumModels = try context.fetch(albumFetch).filter { !$0.isDeleted }
        var artistFetch = FetchDescriptor<LocalArtistRecord>()
        artistFetch.relationshipKeyPathsForPrefetching = [\.tracks, \.albums]
        let artistModels = try context.fetch(artistFetch).filter { !$0.isDeleted }
        var playlistFetch = FetchDescriptor<Playlist>()
        playlistFetch.relationshipKeyPathsForPrefetching = [\.entries]
        let playlistModels = try context.fetch(playlistFetch).filter { !$0.isDeleted }
        var saved = Set(trackModels.filter(\.isExplicitlySaved).map(\.localID)), favorite = Set<UUID>()
        for entry in entryModels {
            guard let id = entry.record?.localID, let parent = entry.playlist else { continue }
            if parent.kind == .playlist || parent.kind == .favorites { saved.insert(id) }
            if parent.kind == .favorites && parent.ownership == .local { favorite.insert(id) }
        }
        let tracks = trackModels.map { LibraryTrackValue($0, knownMembership: (favorite.contains($0.localID), saved.contains($0.localID))) }
        let albums = albumModels.map { record in
            LibraryAlbumValue(record, knownLibrary: record.isFavorite || record.tracks.contains { !$0.isDeleted && saved.contains($0.localID) })
        }
        let artists = artistModels.map { record in
            LibraryArtistValue(record, knownLibrary: record.isFavorite || record.tracks.contains { !$0.isDeleted && saved.contains($0.localID) })
        }
        let playlists = playlistModels.map { LibraryPlaylistValue($0) }
        let entries = entryModels.map(LibraryEntryValue.init)
        let genres = try context.fetch(FetchDescriptor<Genre>()).filter { !$0.isDeleted }.map(LibraryGenreValue.init)
        let aliases = try context.fetch(FetchDescriptor<LibraryIdentityAlias>()).filter { !$0.isDeleted }.compactMap { value in
            LibraryIdentityKind(rawValue: value.kindRaw).map { LibraryIdentityAliasValue(kind: $0, retiredID: value.retiredID, survivorID: value.survivorID) }
        }
        let result = LibraryReadSnapshot(tracks: tracks, albums: albums, artists: artists,
                                        playlists: playlists, entries: entries, genres: genres, aliases: aliases)
        withExtendedLifetime((trackModels, entryModels, albumModels, artistModels, playlistModels)) {}
        return result
    }

}

nonisolated struct LibraryTrackValue: Identifiable, Hashable, Codable, Sendable {
    let localID: UUID
    var id: UUID { localID }
    let matchKey: String
    let title: String
    let artistNames: [String]
    let albumName: String
    let duration: Double
    let trackNumber: Int
    let discNumber: Int
    let genreName: String
    let addedAt: Date
    var playCount: Int
    let metadataSourceRaw: String?
    let localStreamURL: String?
    let embeddedLyrics: String
    let embeddedTranslation: String
    let artworkURL: String?
    let albumID: UUID?
    let artistIDs: [UUID]
    let providerReferences: [CatalogTrackReference]
    var isFavorite: Bool
    var isInLibrary: Bool
    var isExplicitlySaved: Bool = false

    init(_ record: LocalTrackRecord, knownMembership: (favorite: Bool, saved: Bool)? = nil) {
        localID = record.localID; matchKey = record.matchKey; title = record.title
        artistNames = record.artistNames; albumName = record.albumName; duration = record.duration
        trackNumber = record.trackNumber; discNumber = record.discNumber; genreName = record.genreName
        addedAt = record.addedAt; playCount = record.playCount; metadataSourceRaw = record.metadataSourceRaw
        localStreamURL = record.localStreamURL; embeddedLyrics = record.embeddedLyrics; embeddedTranslation = record.embeddedTranslation
        artworkURL = record.artworkURL; albumID = record.album.flatMap { $0.isDeleted ? nil : $0.localID }; artistIDs = record.artists.filter { !$0.isDeleted }.map(\.localID)
        providerReferences = record.providerReferences
        isFavorite = knownMembership?.favorite ?? record.entries.contains { !$0.isDeleted && $0.playlist?.isDeleted == false && $0.playlist?.kind == .favorites && $0.playlist?.ownership == .local }
        isExplicitlySaved = record.isExplicitlySaved
        isInLibrary = record.isExplicitlySaved || (knownMembership?.saved ?? record.entries.contains { !$0.isDeleted && $0.playlist?.isDeleted == false && ($0.playlist?.kind == .playlist || $0.playlist?.kind == .favorites) })
    }

    func catalogSnapshot(reference: CatalogTrackReference? = nil,
                         artists: [LibraryArtistValue] = [], album: LibraryAlbumValue? = nil) -> MusicTrackSnapshot {
        let endpoint = reference.flatMap { $0.id.providerID.isEmpty ? nil : $0 } ?? providerReferences.first
        let source = endpoint?.id.source ?? .mock
        let credits = artists.map { artist -> MusicArtistSnapshot in
            let id = artist.providerIDs.first { $0.source == source }
            var credit = MusicArtistSnapshot(source: source, providerID: id?.providerID ?? "display:" + artist.localID.uuidString,
                                             name: artist.name, artworkURL: artist.artworkURL)
            credit.alternateIDs = artist.providerIDs
            return credit
        }
        let albumSnapshot = album.map { album -> MusicAlbumSnapshot in
            let id = album.providerIDs.first { $0.source == source }
            var value = MusicAlbumSnapshot(source: source, providerID: id?.providerID ?? "display:" + album.localID.uuidString,
                                           title: album.title, artists: credits, artworkURL: album.artworkURL, releaseDate: album.releaseDate)
            value.alternateIDs = album.providerIDs
            return value
        }
        var value = MusicTrackSnapshot(source: source, catalogID: endpoint?.id.providerID ?? "",
                                       playbackID: endpoint?.playbackID ?? "", providerType: endpoint?.providerType,
                                       title: title, artists: artistNames, album: albumName, pictureID: artworkURL,
                                       lyricID: endpoint?.lyricID, duration: duration,
                                       artistSnapshots: credits.isEmpty ? nil : credits, albumSnapshot: albumSnapshot)
        value.alternateProviders = providerReferences
        value.hasPrimaryProvider = endpoint != nil
        return value
    }

    @MainActor func projection(in snapshot: LibraryReadSnapshot, reference: CatalogTrackReference? = nil) -> Track {
        let endpoint = reference ?? providerReferences.first
        let source = endpoint?.id.source ?? .mock
        let album = albumID.flatMap { snapshot.albumsByID[$0] }
        let value = Track(localID: localID, source: source, providerID: endpoint?.id.providerID ?? "",
                          playbackID: endpoint?.playbackID ?? "", providerType: endpoint?.providerType,
                          name: title, artistNames: artistNames,
                          albumID: album?.providerIDs.first { $0.source == source }?.providerID,
                          albumName: albumName, pictureID: artworkURL, lyricID: endpoint?.lyricID,
                          duration: duration, trackNumber: trackNumber, discNumber: discNumber,
                          streamURL: localStreamURL, genreName: genreName, lyrics: embeddedLyrics,
                          translatedLyrics: embeddedTranslation, isInLibrary: isInLibrary, addedAt: addedAt)
        value.displayValue = self
        value.playCount = playCount
        value.album = album?.projection(in: snapshot, source: source)
        value.artists = artistIDs.compactMap { snapshot.artistsByID[$0]?.projection(in: snapshot, source: source) }
        return value
    }
}

nonisolated struct LibraryAlbumValue: Identifiable, Hashable, Codable, Sendable {
    let localID: UUID
    var id: UUID { localID }
    let matchKey: String
    let title: String
    let releaseDate: Date?
    let genreName: String
    let addedAt: Date
    let metadataSourceRaw: String?
    let artistID: UUID?
    let trackIDs: [UUID]
    var isFavorite: Bool
    var isInLibrary: Bool
    let providerIDs: [CatalogEntityID]
    let artworkURL: String?

    init(_ record: LocalAlbumRecord, knownLibrary: Bool? = nil, preserving prior: LibraryAlbumValue? = nil) {
        localID = record.localID; matchKey = record.matchKey; title = record.title
        releaseDate = record.releaseDate; genreName = record.genreName; addedAt = record.addedAt
        metadataSourceRaw = record.metadataSourceRaw; artistID = record.artist.flatMap { $0.isDeleted ? nil : $0.localID }
        trackIDs = prior?.trackIDs ?? record.tracks.filter { !$0.isDeleted }.map(\.localID)
        isFavorite = record.isFavorite; isInLibrary = knownLibrary ?? (record.isFavorite || record.tracks.contains { !$0.isDeleted && $0.isInLibrary })
        providerIDs = record.providerIDs; artworkURL = record.artworkURL
    }
    @MainActor func projection(in snapshot: LibraryReadSnapshot, source: CatalogSource? = nil, includeTracks: Bool = false) -> Album {
        let endpoint = providerIDs.first { $0.source == source } ?? providerIDs.first
        let value = Album(localID: localID, source: endpoint?.source ?? .mock, providerID: endpoint?.providerID ?? "",
                          name: title, pictureID: artworkURL, releaseDate: releaseDate, genreName: genreName,
                          isInLibrary: isInLibrary, addedAt: addedAt,
                          artist: artistID.flatMap { snapshot.artistsByID[$0]?.projection(in: snapshot, source: endpoint?.source) })
        value.displayValue = self
        if includeTracks { value.tracks = trackIDs.compactMap { snapshot.tracksByID[$0]?.projection(in: snapshot) } }
        return value
    }
}

nonisolated struct LibraryArtistValue: Identifiable, Hashable, Codable, Sendable {
    let localID: UUID
    var id: UUID { localID }
    let matchKey: String
    let name: String
    let bio: String
    let addedAt: Date
    let metadataSourceRaw: String?
    let trackIDs: [UUID]
    let albumIDs: [UUID]
    var isFavorite: Bool
    var isInLibrary: Bool
    let providerIDs: [CatalogEntityID]
    let artworkURL: String?
    let artworkSourceRaw: String?
    let artworkProviderID: String?
    let artworkCheckedAt: Date?

    init(_ record: LocalArtistRecord, knownLibrary: Bool? = nil, preserving prior: LibraryArtistValue? = nil) {
        localID = record.localID; matchKey = record.matchKey; name = record.name; bio = record.bio
        addedAt = record.addedAt; metadataSourceRaw = record.metadataSourceRaw
        trackIDs = prior?.trackIDs ?? record.tracks.filter { !$0.isDeleted }.map(\.localID); albumIDs = prior?.albumIDs ?? record.albums.filter { !$0.isDeleted }.map(\.localID)
        isFavorite = record.isFavorite; isInLibrary = knownLibrary ?? (record.isFavorite || record.tracks.contains { !$0.isDeleted && $0.isInLibrary })
        providerIDs = record.providerIDs; artworkURL = record.artworkURL
        artworkSourceRaw = record.artworkSourceRaw; artworkProviderID = record.artworkProviderID; artworkCheckedAt = record.artworkCheckedAt
    }
    @MainActor func projection(in snapshot: LibraryReadSnapshot, source: CatalogSource? = nil, includeContent: Bool = false) -> Artist {
        let endpoint = providerIDs.first { $0.source == source } ?? providerIDs.first
        let value = Artist(localID: localID, source: endpoint?.source ?? .mock, providerID: endpoint?.providerID ?? "",
                           name: name, bio: bio, pictureID: artworkURL,
                           isInLibrary: isInLibrary, addedAt: addedAt)
        value.displayValue = self
        if includeContent {
            value.tracks = trackIDs.compactMap { snapshot.tracksByID[$0]?.projection(in: snapshot) }
            value.albums = albumIDs.compactMap { snapshot.albumsByID[$0]?.projection(in: snapshot) }
        }
        return value
    }
}

nonisolated struct LibraryPlaylistValue: Identifiable, Hashable, Codable, Sendable {
    let localID: UUID
    var id: UUID { localID }
    let source: CatalogSource
    var sourceRaw: String { source.rawValue }
    let providerID: String
    let remoteMutationID: String?
    let name: String
    let descriptionText: String
    let pictureID: String?
    let kind: PlaylistKind
    var kindRaw: String { kind.rawValue }
    let ownership: PlaylistOwnership
    var ownershipRaw: String { ownership.rawValue }
    let ownerAccountID: String?
    let isEditable: Bool
    let allowsRemovingTracks: Bool?
    let isFeatured: Bool
    let isFavorite: Bool
    let createdAt: Date
    let lastSyncedAt: Date?
    let remoteTrackCount: Int
    let entryIDs: [UUID]
    let resolvedArtworkURL: String?
    var count: Int { entryIDs.count }
    var coverSeed: String { name }
    var isSystemCollection: Bool { ownership == .local && (kind == .favorites || kind == .recentlyPlayed) }
    var canAddTracks: Bool { isEditable && kind != .recentlyPlayed }
    var canRemoveEntries: Bool { isSystemCollection || (isEditable && allowsRemovingTracks != false) }
    var canMoveEntries: Bool { !isSystemCollection && isEditable && allowsRemovingTracks != false }
    var acceptsMixedSources: Bool { ownership == .local }
    func accepts(_ track: Track) -> Bool {
        acceptsMixedSources || track.providerReferences.contains { $0.id.source == source }
    }

    init(_ playlist: Playlist, preserving prior: LibraryPlaylistValue? = nil, in snapshot: LibraryReadSnapshot? = nil) {
        localID = playlist.localID; source = playlist.source; providerID = playlist.providerID
        remoteMutationID = playlist.remoteMutationID; name = playlist.name; descriptionText = playlist.descriptionText
        pictureID = playlist.pictureID; kind = playlist.kind; ownership = playlist.ownership
        ownerAccountID = playlist.ownerAccountID; isEditable = playlist.isEditable; isFeatured = playlist.isFeatured
        allowsRemovingTracks = playlist.allowsRemovingTracks
        isFavorite = playlist.isFavorite; createdAt = playlist.createdAt; lastSyncedAt = playlist.lastSyncedAt
        remoteTrackCount = playlist.remoteTrackCount
        if let prior, let snapshot {
            entryIDs = prior.entryIDs
            if playlist.pictureID == prior.pictureID {
                resolvedArtworkURL = prior.resolvedArtworkURL
                return
            }
            resolvedArtworkURL = Self.nonemptyArtwork(playlist.pictureID)
                ?? entryIDs.lazy.compactMap { Self.nonemptyArtwork(snapshot.entriesByID[$0]?.resolvedArtworkURL(in: snapshot)) }.first
            return
        }
        let ordered = playlist.entries.filter { !$0.isDeleted }.sorted {
            if $0.position != $1.position { return $0.position < $1.position }
            if $0.addedAt != $1.addedAt { return $0.addedAt < $1.addedAt }
            return $0.localID.uuidString < $1.localID.uuidString
        }
        entryIDs = ordered.map(\.localID)
        resolvedArtworkURL = Self.nonemptyArtwork(playlist.pictureID)
            ?? ordered.lazy.compactMap { Self.nonemptyArtwork($0.resolvedArtworkURL) }.first
    }
    private static func nonemptyArtwork(_ value: String?) -> String? {
        value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
    func orderedEntries(in snapshot: LibraryReadSnapshot) -> [LibraryEntryValue] { entryIDs.compactMap { snapshot.entriesByID[$0] } }
    @MainActor func orderedTracks(in snapshot: LibraryReadSnapshot) -> [Track] { orderedEntries(in: snapshot).compactMap { $0.resolvedTrack(in: snapshot) } }
}

nonisolated struct LibraryEntryValue: Identifiable, Hashable, Codable, Sendable {
    let localID: UUID
    var id: UUID { localID }
    let playlistID: UUID?
    let recordingID: UUID?
    let providerReference: CatalogTrackReference?
    let position: Int
    let addedAt: Date
    let lastPlayedAt: Date?
    let remoteEntryID: String?
    let recentPlayCount: Int

    /// A read-only browse reference for a directly saved recording, not a playlist entry.
    init(savedTrack: LibraryTrackValue) {
        localID = savedTrack.localID; playlistID = nil; recordingID = savedTrack.localID
        providerReference = savedTrack.providerReferences.first; position = 0; addedAt = savedTrack.addedAt
        lastPlayedAt = nil; remoteEntryID = nil; recentPlayCount = 0
    }
    init(_ entry: PlaylistEntry) {
        localID = entry.localID; playlistID = entry.playlist?.localID
        recordingID = (entry.record ?? entry.track?.identityRecord).flatMap { $0.isDeleted ? nil : $0.localID }
        providerReference = entry.resolvedProviderReference
        position = entry.position; addedAt = entry.addedAt; lastPlayedAt = entry.lastPlayedAt
        remoteEntryID = entry.remoteEntryID; recentPlayCount = entry.recentPlayCount
    }
    @MainActor func resolvedTrack(in snapshot: LibraryReadSnapshot) -> Track? {
        recordingID.flatMap { snapshot.displayTrack(id: $0, reference: providerReference) }
    }
    func resolvedArtworkURL(in snapshot: LibraryReadSnapshot) -> String? {
        guard let recordingID, let id = snapshot.resolve(.track, id: recordingID), let track = snapshot.tracksByID[id] else { return nil }
        return track.artworkURL ?? track.albumID.flatMap { snapshot.albumsByID[$0]?.artworkURL }
    }
}

nonisolated struct LibraryGenreValue: Identifiable, Hashable, Codable, Sendable {
    let localID: UUID
    var id: UUID { localID }
    let name: String
    let artworkSeed: String
    let paletteHex: String
    let sortIndex: Int
    var colors: [ColorHex] { paletteHex.split(separator: ",").map { ColorHex(String($0)) } }
    init(_ genre: Genre) {
        localID = genre.localID; name = genre.name; artworkSeed = genre.artworkSeed; paletteHex = genre.paletteHex; sortIndex = genre.sortIndex
    }
}

nonisolated extension LibraryReadSnapshot {
    struct IncrementalCapture {
        let snapshot: LibraryReadSnapshot
        var playlistIDs: Set<UUID> = []
        var entryIDs: Set<UUID> = []
        var deletedEntryIDs: Set<UUID> = []
        var trackIDs: Set<UUID> = []
        var albumIDs: Set<UUID> = []
        var artistIDs: Set<UUID> = []
    }

    /// A conservative, explicit command contract. Changed-model tracking only
    /// rejects unexpected mutations; old/new collection values define the graph
    /// that must be refreshed. A nil result requests the full background reader.
    static func captureIncrementally(in context: ModelContext, baseline: LibraryReadSnapshot?,
                                     scope: LibraryReadUpdateScope) throws -> IncrementalCapture? {
        guard let baseline else { return nil }
        let changed = context.insertedModelsArray + context.changedModelsArray
        let deleted = context.deletedModelsArray
        switch scope {
        case .full: return nil
        case .playlistHeader(let id):
            guard deleted.isEmpty, context.insertedModelsArray.isEmpty,
                  let prior = baseline.playlistsByID[id],
                  changed.allSatisfy({ ($0 as? Playlist)?.localID == id }) else { return nil }
            var descriptor = FetchDescriptor<Playlist>(predicate: #Predicate { $0.localID == id })
            descriptor.fetchLimit = 1
            guard let playlist = try context.fetch(descriptor).first, !playlist.isDeleted,
                  playlist.kind == prior.kind, playlist.ownership == prior.ownership,
                  playlist.pictureID == prior.pictureID else { return nil }
            let value = LibraryPlaylistValue(playlist, preserving: prior, in: baseline)
            let next = LibraryReadSnapshot(tracks: baseline.tracks, albums: baseline.albums, artists: baseline.artists,
                playlists: baseline.playlists.map { $0.localID == id ? value : $0 },
                entries: baseline.entries, genres: baseline.genres, aliases: baseline.aliases)
            return IncrementalCapture(snapshot: next, playlistIDs: [id])

        case .canonicalFavorite(let kind, let requestedID):
            guard deleted.isEmpty, context.insertedModelsArray.isEmpty,
                  let id = baseline.resolve(kind, id: requestedID) else { return nil }
            switch kind {
            case .album:
                guard let prior = baseline.albumsByID[id],
                      changed.allSatisfy({ ($0 as? LocalAlbumRecord)?.localID == id }) else { return nil }
                var descriptor = FetchDescriptor<LocalAlbumRecord>(predicate: #Predicate { $0.localID == id })
                descriptor.fetchLimit = 1
                guard let record = try context.fetch(descriptor).first, !record.isDeleted else { return nil }
                let member = record.isFavorite || prior.trackIDs.contains { baseline.tracksByID[$0]?.isInLibrary == true }
                let value = LibraryAlbumValue(record, knownLibrary: member, preserving: prior)
                var comparison = value
                comparison.isFavorite = prior.isFavorite; comparison.isInLibrary = prior.isInLibrary
                guard comparison == prior else { return nil }
                let next = LibraryReadSnapshot(tracks: baseline.tracks,
                    albums: baseline.albums.map { $0.localID == id ? value : $0 }, artists: baseline.artists,
                    playlists: baseline.playlists, entries: baseline.entries, genres: baseline.genres, aliases: baseline.aliases)
                return IncrementalCapture(snapshot: next, albumIDs: [id])
            case .artist:
                guard let prior = baseline.artistsByID[id],
                      changed.allSatisfy({ ($0 as? LocalArtistRecord)?.localID == id }) else { return nil }
                var descriptor = FetchDescriptor<LocalArtistRecord>(predicate: #Predicate { $0.localID == id })
                descriptor.fetchLimit = 1
                guard let record = try context.fetch(descriptor).first, !record.isDeleted else { return nil }
                let member = record.isFavorite || prior.trackIDs.contains { baseline.tracksByID[$0]?.isInLibrary == true }
                let value = LibraryArtistValue(record, knownLibrary: member, preserving: prior)
                var comparison = value
                comparison.isFavorite = prior.isFavorite; comparison.isInLibrary = prior.isInLibrary
                guard comparison == prior else { return nil }
                let next = LibraryReadSnapshot(tracks: baseline.tracks, albums: baseline.albums,
                    artists: baseline.artists.map { $0.localID == id ? value : $0 },
                    playlists: baseline.playlists, entries: baseline.entries, genres: baseline.genres, aliases: baseline.aliases)
                return IncrementalCapture(snapshot: next, artistIDs: [id])
            default: return nil
            }

        case .systemCollection(let kind):
            guard kind == .favorites || kind == .recentlyPlayed else { return nil }
            let previousPlaylists = baseline.playlists.filter { $0.ownership == .local && $0.kind == kind }
            // Consolidation of legacy duplicate parents remains a full read.
            guard previousPlaylists.count <= 1 else { return nil }
            let rawKind = kind.rawValue, localOwnership = PlaylistOwnership.local.rawValue
            var descriptor = FetchDescriptor<Playlist>(predicate: #Predicate {
                $0.kindRaw == rawKind && $0.ownershipRaw == localOwnership
            })
            descriptor.relationshipKeyPathsForPrefetching = [\.entries]
            let currentPlaylists = try context.fetch(descriptor).filter { !$0.isDeleted }
            guard currentPlaylists.count <= 1 else { return nil }
            let priorIDs = Set(previousPlaylists.map(\.localID))
            let currentIDs = Set(currentPlaylists.map(\.localID))
            // Replacing/removing a parent can imply cascades that this scope
            // intentionally does not attempt to infer.
            guard priorIDs.isSubset(of: currentIDs) else { return nil }
            var changedTracks: [UUID: LocalTrackRecord] = [:]
            for model in changed where !model.isDeleted {
                switch model {
                case let value as Playlist:
                    guard currentIDs.contains(value.localID), value.kind == kind, value.ownership == .local else { return nil }
                case let value as PlaylistEntry:
                    guard let parent = value.playlist, currentIDs.contains(parent.localID), !parent.isDeleted,
                          baseline.entriesByID[value.localID]?.playlistID.map({ priorIDs.contains($0) }) ?? true else { return nil }
                case let value as LocalTrackRecord:
                    guard baseline.tracksByID[value.localID] != nil else { return nil }
                    changedTracks[value.localID] = value
                default: return nil // identity, metadata, legacy or other domains
                }
            }
            for model in deleted {
                guard let entry = model as? PlaylistEntry,
                      let oldParent = baseline.entriesByID[entry.localID]?.playlistID,
                      priorIDs.contains(oldParent) else { return nil }
            }
            let currentEntryModels = currentPlaylists.flatMap(\.entries).filter { !$0.isDeleted }
            guard currentEntryModels.allSatisfy({ entry in
                guard entry.track == nil, let record = entry.record, !record.isDeleted else { return false }
                return baseline.tracksByID[record.localID] != nil
            }) else { return nil }
            let currentEntries = currentEntryModels.map(LibraryEntryValue.init)
            let previousEntries = baseline.entries.filter { $0.playlistID.map(priorIDs.contains) ?? false }
            let entries = baseline.entries.filter { !($0.playlistID.map(priorIDs.contains) ?? false) } + currentEntries
            let previousRecordingIDs = Set(previousEntries.compactMap(\.recordingID))
            let currentRecordingIDs = Set(currentEntries.compactMap(\.recordingID))
            guard previousRecordingIDs.union(currentRecordingIDs).allSatisfy({ baseline.tracksByID[$0] != nil }) else { return nil }
            // This scope keeps kind/ownership fixed. Membership flags depend
            // on existence, not entry position or duplicate count: 2 -> 1 is
            // still a member. Counters changed by playback remain explicit.
            var affectedTrackIDs = previousRecordingIDs.symmetricDifference(currentRecordingIDs)
            affectedTrackIDs.formUnion(changedTracks.keys)

            // Read only explicitly changed canonical rows. A real metadata or
            // identity change requires the complete private reader, even when
            // SwiftData reports only a single changed record.
            var replacements: [UUID: LibraryTrackValue] = [:]
            for (id, record) in changedTracks {
                guard let old = baseline.tracksByID[id] else { return nil }
                let value = LibraryTrackValue(record, knownMembership: (old.isFavorite, old.isInLibrary))
                var comparison = value
                comparison.playCount = old.playCount
                guard comparison == old else { return nil }
                replacements[id] = value
            }
            let playlists = baseline.playlists.filter { !priorIDs.contains($0.localID) }
                + currentPlaylists.map { LibraryPlaylistValue($0) }
            let playlistByID = Dictionary(playlists.map { ($0.localID, $0) }, uniquingKeysWith: { _, last in last })
            var saved = Set<UUID>(), favorite = Set<UUID>()
            for entry in entries {
                guard let rawID = entry.recordingID, let id = baseline.resolve(.track, id: rawID),
                      affectedTrackIDs.contains(id), let parentID = entry.playlistID,
                      let parent = playlistByID[parentID] else { continue }
                if parent.kind == .playlist || parent.kind == .favorites { saved.insert(id) }
                if parent.kind == .favorites && parent.ownership == .local { favorite.insert(id) }
            }
            let tracks = baseline.tracks.map { original in
                guard affectedTrackIDs.contains(original.localID) else { return original }
                var value = replacements[original.localID] ?? original
                value.isFavorite = favorite.contains(value.localID)
                value.isInLibrary = value.isExplicitlySaved || saved.contains(value.localID)
                return value
            }
            let trackByID = Dictionary(tracks.map { ($0.localID, $0) }, uniquingKeysWith: { _, last in last })
            let affectedAlbumIDs = Set(affectedTrackIDs.compactMap { baseline.tracksByID[$0]?.albumID })
            let affectedArtistIDs = Set(affectedTrackIDs.flatMap { baseline.tracksByID[$0]?.artistIDs ?? [] })
            let albums = baseline.albums.map { original in
                guard affectedAlbumIDs.contains(original.localID) else { return original }
                var value = original
                value.isInLibrary = value.isFavorite || value.trackIDs.contains { trackByID[$0]?.isInLibrary == true }
                return value
            }
            let artists = baseline.artists.map { original in
                guard affectedArtistIDs.contains(original.localID) else { return original }
                var value = original
                value.isInLibrary = value.isFavorite || value.trackIDs.contains { trackByID[$0]?.isInLibrary == true }
                return value
            }
            let next = LibraryReadSnapshot(tracks: tracks, albums: albums, artists: artists, playlists: playlists,
                                           entries: entries, genres: baseline.genres, aliases: baseline.aliases)
            let entryIDs = Set(currentEntries.map(\.localID))
            return IncrementalCapture(snapshot: next, playlistIDs: currentIDs, entryIDs: entryIDs,
                deletedEntryIDs: Set(previousEntries.map(\.localID)).subtracting(entryIDs),
                trackIDs: affectedTrackIDs, albumIDs: affectedAlbumIDs, artistIDs: affectedArtistIDs)
        }
    }
}
