import Foundation
import SwiftData

/// Durable entities own user data. Provider models are disposable projections.
@Model
nonisolated final class LocalTrackRecord {
    var title: String = ""
    var artistNames: [String] = []
    var albumName: String = ""
    var duration: Double = 0
    var trackNumber: Int = 1
    var discNumber: Int = 1
    var genreName: String = ""
    var addedAt: Date = Date.distantPast
    var playCount: Int = 0
    var isExplicitlySaved: Bool = false
    var metadataSourceRaw: String?
    var localStreamURL: String?
    var embeddedLyrics: String = ""
    var embeddedTranslation: String = ""
    var album: LocalAlbumRecord?
    var artists: [LocalArtistRecord] = []
    @Relationship(deleteRule: .nullify, inverse: \PlaylistEntry.record)
    var entries: [PlaylistEntry] = []
    @Attribute(.unique) var localID: UUID
    var matchKey: String
    var providerReferencesData: Data?
    var artworkURL: String?
    @Relationship(deleteRule: .nullify, inverse: \Track.localRecord)
    var variants: [Track] = []

    init(matchKey: String) {
        localID = UUID()
        self.matchKey = matchKey
    }
}

@Model
nonisolated final class LocalAlbumRecord {
    var title: String = ""
    var releaseDate: Date?
    var genreName: String = ""
    var addedAt: Date = Date.distantPast
    var metadataSourceRaw: String?
    var artist: LocalArtistRecord?
    @Relationship(deleteRule: .nullify, inverse: \LocalTrackRecord.album)
    var tracks: [LocalTrackRecord] = []
    var isFavorite: Bool = false
    @Attribute(.unique) var localID: UUID
    var matchKey: String
    var providerReferencesData: Data?
    var artworkURL: String?
    @Relationship(deleteRule: .nullify, inverse: \Album.localRecord)
    var variants: [Album] = []

    init(matchKey: String) {
        localID = UUID()
        self.matchKey = matchKey
    }
}

@Model
nonisolated final class LocalArtistRecord {
    var name: String = ""
    var bio: String = ""
    var addedAt: Date = Date.distantPast
    var metadataSourceRaw: String?
    @Relationship(deleteRule: .nullify, inverse: \LocalTrackRecord.artists)
    var tracks: [LocalTrackRecord] = []
    @Relationship(deleteRule: .nullify, inverse: \LocalAlbumRecord.artist)
    var albums: [LocalAlbumRecord] = []
    var isFavorite: Bool = false
    var artworkSourceRaw: String?
    var artworkProviderID: String?
    var artworkCheckedAt: Date?
    @Attribute(.unique) var localID: UUID
    var matchKey: String
    var providerReferencesData: Data?
    var artworkURL: String?
    @Relationship(deleteRule: .nullify, inverse: \Artist.localRecord)
    var variants: [Artist] = []

    init(matchKey: String) {
        localID = UUID()
        self.matchKey = matchKey
    }
}

/// Preserve version labels and punctuation. Do not infer aliases or translations.
nonisolated enum LibraryIdentityKey {
    static func albumGroupKey(_ track: Track) -> String {
        if let localID = track.album?.canonicalID { return localID.uuidString }
        if let album = track.album { return "\(album.sourceRaw):album:\(album.providerID)" }
        if let id = track.albumID, !id.hasPrefix("display:") { return "\(track.sourceRaw):album:\(id)" }
        return "\(track.sourceRaw):album-name:\(track.albumName):\(track.artistName)"
    }

    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func joined(_ values: [String]) -> String {
        values.map { value in
            let normalized = normalized(value)
            return "\(normalized.utf8.count):\(normalized)"
        }.joined(separator: "|")
    }
}

extension LocalTrackRecord {
    var isInLibrary: Bool {
        isExplicitlySaved || entries.contains { $0.playlist?.kind == .playlist || $0.playlist?.kind == .favorites }
    }
    var providerReferences: [CatalogTrackReference] {
        let values = providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogTrackReference].self, from: $0) } ?? []
        return CatalogSourcePriority.ordered(values, by: { $0.id.source })
    }

    var isFavorite: Bool {
        entries.contains { $0.playlist?.kind == .favorites && $0.playlist?.ownership == .local }
    }

    /// Compatibility view model, never inserted into SwiftData. Its ID belongs
    /// to the entity, regardless of which provider supplies this playback.
    func projection(reference: CatalogTrackReference? = nil, isInLibrary knownMembership: Bool? = nil) -> Track {
        let endpoint = reference ?? providerReferences.first
        let source = endpoint?.id.source ?? .mock
        let value = Track(localID: localID, source: source,
                          providerID: endpoint?.id.providerID ?? "", playbackID: endpoint?.playbackID ?? "",
                          providerType: endpoint?.providerType, name: title, artistNames: artistNames,
                          albumID: album?.providerIDs.first { $0.source == source }?.providerID,
                          albumName: albumName, pictureID: artworkURL, lyricID: endpoint?.lyricID,
                          duration: duration, trackNumber: trackNumber, discNumber: discNumber,
                          streamURL: localStreamURL, genreName: genreName,
                          lyrics: embeddedLyrics, translatedLyrics: embeddedTranslation,
                          isInLibrary: knownMembership ?? isInLibrary, addedAt: addedAt)
        value.entityRecord = self
        value.album = album?.projection(source: source)
        value.artists = artists.map { $0.projection(source: source) }
        return value
    }
}

extension LocalAlbumRecord {
    var providerIDs: [CatalogEntityID] {
        let ids = providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogEntityID].self, from: $0) } ?? []
        return CatalogSourcePriority.ordered(ids, by: \.source)
    }

    func projection(source: CatalogSource? = nil, includeTracks: Bool = false) -> Album {
        let id = providerIDs.first { $0.source == source } ?? providerIDs.first
        let value = Album(localID: localID, source: id?.source ?? .mock,
                          providerID: id?.providerID ?? "", name: title, pictureID: artworkURL,
                          releaseDate: releaseDate, genreName: genreName, addedAt: addedAt,
                          artist: artist?.projection(source: id?.source))
        value.entityRecord = self
        if includeTracks { value.tracks = tracks.map { $0.projection() } }
        return value
    }
}

extension LocalArtistRecord {
    var providerIDs: [CatalogEntityID] {
        let ids = providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogEntityID].self, from: $0) } ?? []
        return CatalogSourcePriority.ordered(ids, by: \.source)
    }

    func projection(source: CatalogSource? = nil, includeContent: Bool = false) -> Artist {
        let id = providerIDs.first { $0.source == source } ?? providerIDs.first
        let value = Artist(localID: localID, source: id?.source ?? .mock,
                           providerID: id?.providerID ?? "", name: name, bio: bio,
                           pictureID: artworkURL, addedAt: addedAt)
        value.entityRecord = self
        if includeContent {
            value.tracks = tracks.map { $0.projection() }
            value.albums = albums.map { $0.projection(includeTracks: true) }
        }
        return value
    }
}

extension Track {
    var providerReference: CatalogTrackReference {
        CatalogTrackReference(id: CatalogEntityID(source: source, kind: .track, providerID: providerID),
                              playbackID: playbackID, providerType: providerType, lyricID: lyricID, duration: duration)
    }
}
