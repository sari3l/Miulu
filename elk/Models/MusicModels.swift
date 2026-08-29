import Foundation
import SwiftData

nonisolated enum CatalogSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case mock
    case netease
    case qq
    case joox
    case spotify

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mock: "资料库"
        case .netease: "网易云音乐"
        case .qq: "QQ 音乐"
        case .joox: "Joox"
        case .spotify: "Spotify"
        }
    }

    var systemImage: String {
        switch self {
        case .mock: "music.note.house"
        case .netease: "waveform.circle"
        case .qq: "music.note.tv"
        case .joox: "music.note.list"
        case .spotify: "dot.radiowaves.left.and.right"
        }
    }

    static let remoteSources: [CatalogSource] = [.netease, .qq, .joox]
}

enum PlaylistKind: String, Codable, CaseIterable, Sendable {
    case playlist
    case radio
    case mix
}

enum ElkSchema {
    static let models: [any PersistentModel.Type] = [
        Artist.self,
        Album.self,
        Track.self,
        Playlist.self,
        PlaylistEntry.self,
        PlayEvent.self,
        Genre.self,
    ]
}

@Model
final class Artist {
    @Attribute(.unique) var sourceKey: String
    var sourceRaw: String
    var externalID: String
    var name: String
    var bio: String
    var artworkSeed: String
    var artworkURL: String?
    var isInLibrary: Bool = true
    var addedAt: Date

    @Relationship(deleteRule: .nullify, inverse: \Album.artist)
    var albums: [Album] = []

    @Relationship(deleteRule: .nullify, inverse: \Track.artists)
    var tracks: [Track] = []

    var source: CatalogSource {
        get { CatalogSource(rawValue: sourceRaw) ?? .mock }
        set { sourceRaw = newValue.rawValue }
    }

    init(
        source: CatalogSource,
        externalID: String,
        name: String,
        bio: String = "",
        artworkSeed: String? = nil,
        artworkURL: String? = nil,
        isInLibrary: Bool = true,
        addedAt: Date = .now
    ) {
        self.sourceRaw = source.rawValue
        self.externalID = externalID
        self.sourceKey = "\(source.rawValue):artist:\(externalID)"
        self.name = name
        self.bio = bio
        self.artworkSeed = artworkSeed ?? name
        self.artworkURL = artworkURL
        self.isInLibrary = isInLibrary
        self.addedAt = addedAt
    }
}

@Model
final class Album {
    @Attribute(.unique) var sourceKey: String
    var sourceRaw: String
    var externalID: String
    var title: String
    var artworkSeed: String
    var artworkURL: String?
    var releaseDate: Date?
    var genreName: String
    var isInLibrary: Bool
    var addedAt: Date
    var artist: Artist?

    @Relationship(deleteRule: .cascade, inverse: \Track.album)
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
        source: CatalogSource,
        externalID: String,
        title: String,
        artworkSeed: String? = nil,
        artworkURL: String? = nil,
        releaseDate: Date? = nil,
        genreName: String = "",
        isInLibrary: Bool = true,
        addedAt: Date = .now,
        artist: Artist? = nil
    ) {
        self.sourceRaw = source.rawValue
        self.externalID = externalID
        self.sourceKey = "\(source.rawValue):album:\(externalID)"
        self.title = title
        self.artworkSeed = artworkSeed ?? title
        self.artworkURL = artworkURL
        self.releaseDate = releaseDate
        self.genreName = genreName
        self.isInLibrary = isInLibrary
        self.addedAt = addedAt
        self.artist = artist
    }
}

@Model
final class Track {
    @Attribute(.unique) var sourceKey: String
    var sourceRaw: String
    var externalID: String
    var title: String
    var duration: TimeInterval
    var trackNumber: Int
    var discNumber: Int
    var artworkSeed: String
    var artworkURL: String?
    var streamURL: String?
    var genreName: String
    var lyrics: String
    var isFavorite: Bool
    var isInLibrary: Bool = true
    var addedAt: Date
    var album: Album?
    var artists: [Artist] = []

    @Relationship(deleteRule: .cascade, inverse: \PlaylistEntry.track)
    var playlistEntries: [PlaylistEntry] = []

    @Relationship(deleteRule: .cascade, inverse: \PlayEvent.track)
    var playEvents: [PlayEvent] = []

    var source: CatalogSource {
        get { CatalogSource(rawValue: sourceRaw) ?? .mock }
        set { sourceRaw = newValue.rawValue }
    }

    var artistName: String {
        let names = artists.map(\.name)
        if !names.isEmpty { return names.joined(separator: " / ") }
        return album?.artist?.name ?? "未知艺人"
    }

    var coverSeed: String {
        if !artworkSeed.isEmpty { return artworkSeed }
        return album?.artworkSeed ?? title
    }

    var coverURL: String? { artworkURL ?? album?.artworkURL }

    init(
        source: CatalogSource,
        externalID: String,
        title: String,
        duration: TimeInterval,
        trackNumber: Int = 1,
        discNumber: Int = 1,
        artworkSeed: String = "",
        artworkURL: String? = nil,
        streamURL: String? = nil,
        genreName: String = "",
        lyrics: String = "",
        isFavorite: Bool = false,
        isInLibrary: Bool = true,
        addedAt: Date = .now,
        album: Album? = nil,
        artists: [Artist] = []
    ) {
        self.sourceRaw = source.rawValue
        self.externalID = externalID
        self.sourceKey = "\(source.rawValue):track:\(externalID)"
        self.title = title
        self.duration = duration
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.artworkSeed = artworkSeed
        self.artworkURL = artworkURL
        self.streamURL = streamURL
        self.genreName = genreName
        self.lyrics = lyrics
        self.isFavorite = isFavorite
        self.isInLibrary = isInLibrary
        self.addedAt = addedAt
        self.album = album
        self.artists = artists
    }
}

@Model
final class Playlist {
    @Attribute(.unique) var sourceKey: String
    var sourceRaw: String
    var externalID: String
    var title: String
    var subtitle: String
    var artworkSeed: String
    var artworkURL: String?
    var kindRaw: String
    var isUserCreated: Bool
    var isFeatured: Bool
    var isInLibrary: Bool
    var createdAt: Date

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

    var orderedTracks: [Track] {
        entries.sorted { $0.position < $1.position }.compactMap(\.track)
    }

    init(
        source: CatalogSource,
        externalID: String,
        title: String,
        subtitle: String = "",
        artworkSeed: String? = nil,
        artworkURL: String? = nil,
        kind: PlaylistKind = .playlist,
        isUserCreated: Bool = false,
        isFeatured: Bool = false,
        isInLibrary: Bool = true,
        createdAt: Date = .now
    ) {
        self.sourceRaw = source.rawValue
        self.externalID = externalID
        self.sourceKey = "\(source.rawValue):playlist:\(externalID)"
        self.title = title
        self.subtitle = subtitle
        self.artworkSeed = artworkSeed ?? title
        self.artworkURL = artworkURL
        self.kindRaw = kind.rawValue
        self.isUserCreated = isUserCreated
        self.isFeatured = isFeatured
        self.isInLibrary = isInLibrary
        self.createdAt = createdAt
    }
}

@Model
final class PlaylistEntry {
    var position: Int
    var playlist: Playlist?
    var track: Track?

    init(position: Int, playlist: Playlist? = nil, track: Track? = nil) {
        self.position = position
        self.playlist = playlist
        self.track = track
    }
}

@Model
final class PlayEvent {
    var playedAt: Date
    var track: Track?

    init(playedAt: Date = .now, track: Track? = nil) {
        self.playedAt = playedAt
        self.track = track
    }
}

@Model
final class Genre {
    @Attribute(.unique) var sourceKey: String
    var name: String
    var artworkSeed: String
    var paletteHex: String
    var sortIndex: Int

    var colors: [ColorHex] {
        paletteHex.split(separator: ",").map { ColorHex(String($0)) }
    }

    init(
        name: String,
        artworkSeed: String? = nil,
        paletteHex: String,
        sortIndex: Int
    ) {
        self.sourceKey = "mock:genre:\(name)"
        self.name = name
        self.artworkSeed = artworkSeed ?? name
        self.paletteHex = paletteHex
        self.sortIndex = sortIndex
    }
}

struct ColorHex: Hashable {
    var hex: String
    init(_ hex: String) { self.hex = hex.trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension TimeInterval {
    var mmss: String {
        let total = max(0, Int(self.rounded()))
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}
