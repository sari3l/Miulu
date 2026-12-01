import Foundation
import SwiftData

nonisolated struct CatalogSource: RawRepresentable, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    let rawValue: String
    init?(rawValue: String) {
        guard !rawValue.isEmpty else { return nil }
        self.rawValue = rawValue
    }
    static let mock = CatalogSource(rawValue: "mock")!
    static let netease = CatalogSource(rawValue: "netease")!
    static let qq = CatalogSource(rawValue: "qq")!
    static let joox = CatalogSource(rawValue: "joox")!
    static let spotify = CatalogSource(rawValue: "spotify")!
    static let appleMusic = CatalogSource(rawValue: "appleMusic")!
    static let allCases: [CatalogSource] = [.mock, .netease, .qq, .joox, .spotify, .appleMusic]

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Empty source ID")
        }
        self = value
    }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mock: "资料库"
        case .netease: "网易云音乐"
        case .qq: "QQ 音乐"
        case .joox: "Joox"
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        default: rawValue
        }
    }

    var systemImage: String {
        switch self {
        case .mock: "music.note.house"
        case .netease: "waveform.circle"
        case .qq: "music.note.tv"
        case .joox: "music.note.list"
        case .spotify: "dot.radiowaves.left.and.right"
        case .appleMusic: "music.note"
        default: "music.note"
        }
    }

    static var remoteSources: [CatalogSource] {
        CatalogSourcePriority.ordered([.netease, .qq, .joox, .appleMusic], by: { $0 })
    }
}

/// Release-owned policy, deliberately absent from user preferences and storage.
/// Higher weights win among available endpoints; they never require discovering
/// or persisting an otherwise unknown provider mapping.
nonisolated enum CatalogSourcePriority {
    private static let weights: [CatalogSource: Int] = [
        .appleMusic: 400,
        .qq: 300,
        .netease: 200,
        .joox: 100,
    ]

    static func weight(_ source: CatalogSource) -> Int { weights[source] ?? 0 }

    /// Preserve provider ranking among equal-priority items.
    static func ordered<Value>(_ values: [Value], by source: (Value) -> CatalogSource) -> [Value] {
        let priorities = values.map { weight(source($0)) }
        let indices = values.indices.sorted {
            if priorities[$0] != priorities[$1] { return priorities[$0] > priorities[$1] }
            return $0 < $1
        }
        return indices.map { values[$0] }
    }
}

nonisolated enum PlaylistKind: String, Codable, CaseIterable, Sendable {
    case playlist
    case radio
    case mix
    case favorites
    case recentlyPlayed
}

nonisolated enum PlaylistOwnership: String, Codable, CaseIterable, Sendable {
    case local
    case account
}

nonisolated enum MiuluSchema {
    static let models: [any PersistentModel.Type] = [
        Artist.self,
        Album.self,
        Track.self,
        Playlist.self,
        PlaylistEntry.self,
        Genre.self,
        LocalTrackRecord.self,
        LocalAlbumRecord.self,
        LocalArtistRecord.self,
        LibraryIdentityAlias.self,
    ]
}

@Model
nonisolated final class Artist {
    /// Read-store projections contain values only; they never retain a database entity.
    @Transient var displayValue: LibraryArtistValue?
    @Transient var entityRecord: LocalArtistRecord?
    var identityRecord: LocalArtistRecord? { displayValue == nil ? entityRecord ?? localRecord : nil }
    var canonicalID: UUID? { displayValue?.localID ?? identityRecord?.localID }
    var localRecord: LocalArtistRecord?
    @Attribute(.unique) var localID: UUID
    var sourceRaw: String
    var providerID: String
    var name: String
    var bio: String
    var pictureID: String?
    var isInLibrary: Bool
    var addedAt: Date

    @Relationship(deleteRule: .nullify, inverse: \Album.artist)
    var albums: [Album] = []

    @Relationship(deleteRule: .nullify, inverse: \Track.artists)
    var tracks: [Track] = []

    var source: CatalogSource {
        get { CatalogSource(rawValue: sourceRaw) ?? .mock }
        set { sourceRaw = newValue.rawValue }
    }

    /// Resolves artwork for older QQ Music artists that were persisted before
    /// singer artwork URLs were included in catalog snapshots.
    var artworkURL: String? {
        if let artworkURL = displayValue?.artworkURL { return artworkURL }
        if displayValue == nil, let artworkURL = identityRecord?.artworkURL { return artworkURL }
        if let pictureID = pictureID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pictureID.isEmpty {
            return pictureID
        }

        let singerMID = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source == .qq,
              singerMID.unicodeScalars.count == 14,
              singerMID.unicodeScalars.allSatisfy({ scalar in
                  (65...90).contains(scalar.value)
                      || (97...122).contains(scalar.value)
                      || (48...57).contains(scalar.value)
              })
        else {
            return nil
        }

        return "https://y.gtimg.cn/music/photo_new/T001R300x300M000\(singerMID).jpg?max_age=2592000"
    }

    init(
        localID: UUID = UUID(),
        source: CatalogSource,
        providerID: String,
        name: String,
        bio: String = "",
        pictureID: String? = nil,
        isInLibrary: Bool = true,
        addedAt: Date = .now
    ) {
        self.localID = localID
        self.sourceRaw = source.rawValue
        self.providerID = providerID
        self.name = name
        self.bio = bio
        self.pictureID = pictureID
        self.isInLibrary = isInLibrary
        self.addedAt = addedAt
    }
}

@Model
nonisolated final class Album {
    /// Read-store projections contain values only; they never retain a database entity.
    @Transient var displayValue: LibraryAlbumValue?
    @Transient var entityRecord: LocalAlbumRecord?
    var identityRecord: LocalAlbumRecord? { displayValue == nil ? entityRecord ?? localRecord : nil }
    var canonicalID: UUID? { displayValue?.localID ?? identityRecord?.localID }
    var localRecord: LocalAlbumRecord?
    @Attribute(.unique) var localID: UUID
    var sourceRaw: String
    var providerID: String
    var name: String
    var pictureID: String?
    var releaseDate: Date?
    var genreName: String
    var isInLibrary: Bool
    var addedAt: Date
    var artist: Artist?

    @Relationship(deleteRule: .nullify, inverse: \Track.album)
    var tracks: [Track] = []

    var source: CatalogSource {
        get { CatalogSource(rawValue: sourceRaw) ?? .mock }
        set { sourceRaw = newValue.rawValue }
    }

    var orderedTracks: [Track] {
        tracks.sorted {
            if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
            return $0.trackNumber < $1.trackNumber
        }
    }

    var artistName: String { artist?.name ?? "未知艺人" }

    var yearText: String {
        guard let releaseDate else { return "" }
        return String(Calendar.current.component(.year, from: releaseDate))
    }

    init(
        localID: UUID = UUID(),
        source: CatalogSource,
        providerID: String,
        name: String,
        pictureID: String? = nil,
        releaseDate: Date? = nil,
        genreName: String = "",
        isInLibrary: Bool = true,
        addedAt: Date = .now,
        artist: Artist? = nil
    ) {
        self.localID = localID
        self.sourceRaw = source.rawValue
        self.providerID = providerID
        self.name = name
        self.pictureID = pictureID
        self.releaseDate = releaseDate
        self.genreName = genreName
        self.isInLibrary = isInLibrary
        self.addedAt = addedAt
        self.artist = artist
    }
}

@Model
nonisolated final class Track {
    /// Read-store projections contain values only; they never retain a database entity.
    @Transient var displayValue: LibraryTrackValue?
    @Transient var entityRecord: LocalTrackRecord?
    var identityRecord: LocalTrackRecord? { displayValue == nil ? entityRecord ?? localRecord : nil }
    var canonicalID: UUID? { displayValue?.localID ?? identityRecord?.localID }
    /// Delta marker makes interrupted or repeated legacy migration idempotent.
    var migratedPlayCount: Int = 0
    /// Session-only catalogue metadata for unplayed queue entries. Never stored
    /// in SwiftData; materialization keeps the original artist and album IDs.
    @Transient var pendingCatalogSnapshotData: Data?
    var localRecord: LocalTrackRecord?
    @Attribute(.unique) var localID: UUID
    var sourceRaw: String
    var providerID: String
    var playbackID: String
    var playCount: Int = 0
    var providerType: Int?
    var name: String
    var artistNames: [String]
    var albumID: String?
    var albumName: String
    var pictureID: String?
    var lyricID: String?
    var duration: TimeInterval
    var trackNumber: Int
    var discNumber: Int
    var streamURL: String?
    var genreName: String
    var lyrics: String
    var translatedLyrics: String
    var lyricsProvenance: String?
    var lyricsFetchedAt: Date?
    var isInLibrary: Bool
    var addedAt: Date
    var album: Album?
    var artists: [Artist] = []

    @Relationship(deleteRule: .nullify, inverse: \PlaylistEntry.track)
    var playlistEntries: [PlaylistEntry] = []

    var source: CatalogSource {
        get { CatalogSource(rawValue: sourceRaw) ?? .mock }
        set { sourceRaw = newValue.rawValue }
    }

    var sourceIdentity: String { "\(sourceRaw):\(playbackID)" }
    var libraryIdentity: String { displayValue?.localID.uuidString ?? identityRecord?.localID.uuidString ?? sourceIdentity }

    /// Presentation can use another endpoint's metadata without changing the
    /// original provider payload or the playback route.
    var displayDuration: TimeInterval {
        if duration.isFinite && duration > 0 { return duration }
        if let displayValue { return displayValue.providerReferences.first { $0.duration.isFinite && $0.duration > 0 }?.duration ?? 0 }
        if let known = identityRecord?.variants.first(where: { $0.duration.isFinite && $0.duration > 0 }) {
            return known.duration
        }
        let references = identityRecord?.providerReferencesData.flatMap {
            try? JSONDecoder().decode([CatalogTrackReference].self, from: $0)
        } ?? []
        return references.first { $0.duration.isFinite && $0.duration > 0 }?.duration ?? 0
    }

    var recordingSources: [CatalogSource] {
        if let displayValue {
            return CatalogSourcePriority.ordered(Array(Set(displayValue.providerReferences.map { $0.id.source })).sorted { $0.rawValue < $1.rawValue }, by: { $0 })
        }
        if let record = entityRecord {
            return CatalogSourcePriority.ordered(Array(Set(record.providerReferences.map { $0.id.source })).sorted { $0.rawValue < $1.rawValue }, by: { $0 })
        }
        let references = identityRecord?.providerReferencesData.flatMap {
            try? JSONDecoder().decode([CatalogTrackReference].self, from: $0)
        } ?? []
        let sources = Set([source] + (identityRecord?.variants.map(\.source) ?? []) + references.map { $0.id.source })
            .sorted { $0.rawValue < $1.rawValue }
        return CatalogSourcePriority.ordered(sources, by: { $0 })
    }

    /// Every verified endpoint of the recording, independent of its displayed source.
    var providerReferences: [CatalogTrackReference] {
        if let displayValue { return displayValue.providerReferences }
        if let record = identityRecord { return record.providerReferences }
        if let data = pendingCatalogSnapshotData,
           let snapshot = try? JSONDecoder().decode(MusicTrackSnapshot.self, from: data) {
            return snapshot.providerReferences
        }
        return [providerReference]
    }

    var isFavorite: Bool {
        if let displayValue { return displayValue.isFavorite }
        if let record = entityRecord { return record.isFavorite }
        return (localRecord?.variants ?? [self]).contains { variant in
            variant.playlistEntries.contains {
                $0.playlist?.kind == .favorites && $0.playlist?.ownership == .local
            }
        }
    }

    var artistName: String {
        if !artistNames.isEmpty { return artistNames.joined(separator: " / ") }
        let relatedNames = artists.map(\.name)
        if !relatedNames.isEmpty { return relatedNames.joined(separator: " / ") }
        return album?.artist?.name ?? "未知艺人"
    }

    var coverSeed: String { album?.name ?? name }
    var coverURL: String? {
        if let displayValue { return displayValue.artworkURL ?? pictureID ?? album?.displayValue?.artworkURL ?? album?.pictureID }
        return identityRecord?.artworkURL ?? pictureID ?? album?.identityRecord?.artworkURL ?? album?.pictureID
    }

    init(
        localID: UUID = UUID(),
        source: CatalogSource,
        providerID: String,
        playbackID: String,
        providerType: Int? = nil,
        name: String,
        artistNames: [String] = [],
        albumID: String? = nil,
        albumName: String = "",
        pictureID: String? = nil,
        lyricID: String? = nil,
        duration: TimeInterval,
        trackNumber: Int = 1,
        discNumber: Int = 1,
        streamURL: String? = nil,
        genreName: String = "",
        lyrics: String = "",
        translatedLyrics: String = "",
        lyricsProvenance: String? = nil,
        lyricsFetchedAt: Date? = nil,
        isInLibrary: Bool = true,
        addedAt: Date = .now,
        album: Album? = nil,
        artists: [Artist] = []
    ) {
        self.localID = localID
        self.sourceRaw = source.rawValue
        self.providerID = providerID
        self.playbackID = playbackID
        self.providerType = providerType
        self.name = name
        self.artistNames = artistNames
        self.albumID = albumID
        self.albumName = albumName
        self.pictureID = pictureID
        self.lyricID = lyricID
        self.duration = duration
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.streamURL = streamURL
        self.genreName = genreName
        self.lyrics = lyrics
        self.translatedLyrics = translatedLyrics
        self.lyricsProvenance = lyricsProvenance
        self.lyricsFetchedAt = lyricsFetchedAt
        self.isInLibrary = isInLibrary
        self.addedAt = addedAt
        self.album = album
        self.artists = artists
    }
}

@Model
nonisolated final class Playlist {
    @Attribute(.unique) var localID: UUID
    var sourceRaw: String
    var providerID: String
    var remoteMutationID: String?
    var name: String
    var descriptionText: String
    var pictureID: String?
    var kindRaw: String
    var ownershipRaw: String
    /// `MusicSourceAccount.id` for the login whose remote playlist this mirrors.
    var ownerAccountID: String?
    var isEditable: Bool
    /// Nil preserves editing behavior in databases created before this capability.
    var allowsRemovingTracks: Bool?
    var isFeatured: Bool
    var isFavorite: Bool = false
    var createdAt: Date
    var lastSyncedAt: Date?
    var remoteTrackCount: Int

    @Relationship(deleteRule: .cascade, inverse: \PlaylistEntry.playlist)
    var entries: [PlaylistEntry] = []

    var source: CatalogSource {
        get { CatalogSource(rawValue: sourceRaw) ?? .mock }
        set { sourceRaw = newValue.rawValue }
    }

    var kind: PlaylistKind {
        get { PlaylistKind(rawValue: kindRaw) ?? .playlist }
        set { kindRaw = newValue.rawValue }
    }

    var ownership: PlaylistOwnership {
        get { PlaylistOwnership(rawValue: ownershipRaw) ?? .local }
        set { ownershipRaw = newValue.rawValue }
    }

    var isSystemCollection: Bool {
        ownership == .local && (kind == .favorites || kind == .recentlyPlayed)
    }
    var canAddTracks: Bool { isEditable && kind != .recentlyPlayed }
    var canRemoveEntries: Bool { isSystemCollection || (isEditable && allowsRemovingTracks != false) }
    var canMoveEntries: Bool { !isSystemCollection && isEditable && allowsRemovingTracks != false }
    var acceptsMixedSources: Bool { ownership == .local }

    func accepts(_ track: Track) -> Bool {
        acceptsMixedSources || track.providerReferences.contains { $0.id.source == source }
    }

    var orderedEntries: [PlaylistEntry] {
        entries.sorted {
            if $0.position != $1.position { return $0.position < $1.position }
            return $0.addedAt < $1.addedAt
        }
    }

    var orderedTracks: [Track] { orderedEntries.compactMap(\.resolvedTrack) }
    var coverSeed: String { name }

    init(
        localID: UUID = UUID(),
        source: CatalogSource,
        providerID: String,
        remoteMutationID: String? = nil,
        name: String,
        descriptionText: String = "",
        pictureID: String? = nil,
        kind: PlaylistKind = .playlist,
        ownership: PlaylistOwnership = .local,
        ownerAccountID: String? = nil,
        isEditable: Bool = false,
        allowsRemovingTracks: Bool? = nil,
        isFeatured: Bool = false,
        isFavorite: Bool = false,
        createdAt: Date = .now,
        lastSyncedAt: Date? = nil,
        remoteTrackCount: Int = 0
    ) {
        self.localID = localID
        self.sourceRaw = source.rawValue
        self.providerID = providerID
        self.remoteMutationID = remoteMutationID
        self.name = name
        self.descriptionText = descriptionText
        self.pictureID = pictureID
        self.kindRaw = kind.rawValue
        self.ownershipRaw = ownership.rawValue
        self.ownerAccountID = ownerAccountID
        self.isEditable = isEditable
        self.allowsRemovingTracks = allowsRemovingTracks
        self.isFeatured = isFeatured
        self.isFavorite = isFavorite
        self.createdAt = createdAt
        self.lastSyncedAt = lastSyncedAt
        self.remoteTrackCount = remoteTrackCount
    }
}

@Model
nonisolated final class PlaylistEntry {
    var record: LocalTrackRecord?
    /// Remote playlist mutations retain the exact provider endpoint, separately
    /// from the entity used for membership and playback.
    var providerReferenceData: Data?
    /// Aggregated listens for a recently played recording. Zero migrates legacy history.
    var recentPlayCount: Int = 0
    /// Explicit "add again" entries survive routine local playlist deduplication.
    var isIntentionalDuplicate: Bool = false
    @Attribute(.unique) var localID: UUID
    var position: Int
    var addedAt: Date
    var lastPlayedAt: Date?
    var remoteEntryID: String?
    var playlist: Playlist?
    var track: Track?

    init(
        localID: UUID = UUID(),
        position: Int,
        addedAt: Date = .now,
        lastPlayedAt: Date? = nil,
        remoteEntryID: String? = nil,
        playlist: Playlist? = nil,
        track: Track? = nil
    ) {
        self.localID = localID
        self.position = position
        self.addedAt = addedAt
        self.lastPlayedAt = lastPlayedAt
        self.remoteEntryID = remoteEntryID
        self.playlist = playlist
        self.record = track?.identityRecord
        self.track = track?.entityRecord == nil ? track : nil
        if let track, playlist?.ownership == .account {
            self.providerReferenceData = try? JSONEncoder().encode(track.providerReference)
        }
    }

    var resolvedTrack: Track? {
        resolvedTrack(isInLibrary: nil)
    }

    /// Membership checks must not instantiate a track/album/artist graph.
    var resolvedLibraryIdentity: String? {
        if let record, !record.title.isEmpty || track == nil { return record.localID.uuidString }
        return track?.identityRecord?.localID.uuidString ?? track?.sourceIdentity
    }

    var resolvedProviderReference: CatalogTrackReference? {
        if let record, !record.title.isEmpty || track == nil {
            return providerReferenceData.flatMap { try? JSONDecoder().decode(CatalogTrackReference.self, from: $0) }
                ?? record.providerReferences.first
        }
        return track?.providerReference
    }

    var resolvedSourceIdentity: String? {
        if let reference = resolvedProviderReference { return "\(reference.id.source.rawValue):\(reference.playbackID)" }
        if let record, !record.title.isEmpty || track == nil { return "mock:" }
        return track?.sourceIdentity
    }

    /// Cover-only surfaces must not materialize the complete track/artist graph.
    var resolvedArtworkURL: String? {
        if let record, !record.title.isEmpty || track == nil {
            return record.artworkURL ?? record.album?.artworkURL
        }
        return track?.coverURL
    }

    /// Callers already scoped to saved library membership can avoid observing
    /// all of the record's entries, including unrelated recent-playback events.
    func resolvedTrack(isInLibrary: Bool?) -> Track? {
        guard let record, !record.title.isEmpty || track == nil else { return track }
        let reference = providerReferenceData.flatMap { try? JSONDecoder().decode(CatalogTrackReference.self, from: $0) }
        return record.projection(reference: reference, isInLibrary: isInLibrary)
    }

    func bind(_ value: Track) {
        record = value.identityRecord
        track = value.entityRecord == nil ? value : nil
        providerReferenceData = playlist?.ownership == .account ? try? JSONEncoder().encode(value.providerReference) : nil
    }
}

@Model
nonisolated final class Genre {
    @Attribute(.unique) var localID: UUID
    var name: String
    var artworkSeed: String
    var paletteHex: String
    var sortIndex: Int

    var colors: [ColorHex] {
        paletteHex.split(separator: ",").map { ColorHex(String($0)) }
    }

    init(
        localID: UUID = UUID(),
        name: String,
        artworkSeed: String? = nil,
        paletteHex: String,
        sortIndex: Int
    ) {
        self.localID = localID
        self.name = name
        self.artworkSeed = artworkSeed ?? name
        self.paletteHex = paletteHex
        self.sortIndex = sortIndex
    }
}

nonisolated struct ColorHex: Hashable, Sendable {
    var hex: String
    init(_ hex: String) { self.hex = hex.trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension TimeInterval {
    var mmss: String {
        let total = max(0, Int(self.rounded()))
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}
