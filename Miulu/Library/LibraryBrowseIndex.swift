import Foundation

nonisolated struct LibraryBrowseArtistValue: Hashable, Sendable {
    let id: String
    let name: String
    let artwork: String?
    let favorite: Bool
}

nonisolated struct LibraryBrowseAlbumValue: Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let artwork: String?
    let details: String
    let releaseDate: Date
    let favorite: Bool
    let origins: Set<UUID>
}

nonisolated struct LibraryBrowseTrackValue: Sendable {
    let id: String
    let modelID: UUID
    let sourceID: String
    let title: String
    let artist: String
    let albumName: String
    let genre: String
    let duration: Double
    var plays: Int
    let addedAt: Date
    let favorite: Bool
    let disc: Int
    let number: Int
    let album: LibraryBrowseAlbumValue
    let artists: [LibraryBrowseArtistValue]
    let fullAlbums: [MusicAlbumSnapshot]

    func matches(_ query: String) -> Bool {
        let term = MusicDisplayText.simplified(query.trimmingCharacters(in: .whitespacesAndNewlines))
        return term.isEmpty || [title, artist, albumName, genre].contains {
            MusicDisplayText.simplified($0).localizedStandardContains(term)
        }
    }
}

nonisolated struct LibraryBrowseRequest: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case songs, albums, artists, album, recentlyAdded, genre }
    let kind: Kind
    var query = ""
    var favoritesOnly = false
    var field = "title"
    var descending = false
    var selectedArtistID: String?
    var selectedAlbumID: String?
    var genreName = ""
    var groupingDay: Date?
    var timeZoneID = TimeZone.current.identifier
}

nonisolated struct LibraryBrowseSelection: Sendable {
    var tracks: [String] = []
    var albums: [(id: String, tracks: [String])] = []
    var artists: [String] = []
    var selectedArtistID: String?
    var fullAlbums: [String: [MusicAlbumSnapshot]] = [:]
    var recentGroups: [(period: LibraryRecentPeriod, tracks: [String])] = []
}

/// Models never cross this boundary. All full-library grouping, searching and
/// sorting runs against immutable values on a background task.
nonisolated struct LibraryBrowseIndex: Sendable {
    private(set) var tracks: [String: LibraryBrowseTrackValue]
    let trackIDs: [String]
    let albums: [String: LibraryBrowseAlbumValue]
    let albumTracks: [String: [String]]
    let albumIDs: [String]
    let artists: [String: LibraryBrowseArtistValue]
    let artistTracks: [String: [String]]
    let artistIDs: [String]
    let fullAlbums: [String: [MusicAlbumSnapshot]]

    init(_ values: [LibraryBrowseTrackValue]) throws {
        tracks = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = values.sorted(by: Self.titleOrder)
        trackIDs = ordered.map(\.id)
        var albums: [String: LibraryBrowseAlbumValue] = [:]
        var albumTracks: [String: [LibraryBrowseTrackValue]] = [:]
        var artists: [String: LibraryBrowseArtistValue] = [:]
        var artistTracks: [String: [String]] = [:]
        var artistSourceIDs: [String: Set<String>] = [:]
        for (index, track) in ordered.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            albumTracks[track.album.id, default: []].append(track)
            for artist in track.artists {
                if artists[artist.id] == nil { artists[artist.id] = artist }
                if artistSourceIDs[artist.id, default: []].insert(track.sourceID).inserted {
                    artistTracks[artist.id, default: []].append(track.id)
                }
            }
        }
        var albumTrackIDs: [String: [String]] = [:]
        var fullAlbums: [String: [MusicAlbumSnapshot]] = [:]
        for (id, tracks) in albumTracks {
            try Task.checkCancellation()
            let ordered = tracks.sorted(by: Self.albumTrackOrder)
            albums[id] = ordered.first?.album
            albumTrackIDs[id] = ordered.map(\.id)
            fullAlbums[id] = Self.fullAlbums(in: ordered)
        }
        self.albums = albums
        self.albumTracks = albumTrackIDs
        albumIDs = albums.values.sorted {
            Self.textOrder($0.title, $1.title, lhsID: $0.id, rhsID: $1.id)
        }.map(\.id)
        self.artists = artists
        self.artistTracks = artistTracks
        artistIDs = artists.values.sorted {
            Self.textOrder($0.name, $1.name, lhsID: $0.id, rhsID: $1.id)
        }.map(\.id)
        self.fullAlbums = fullAlbums
    }

    /// Counter-only commits preserve all grouping and title order. The dictionary
    /// copy and changed-row comparison stay on the deriving worker.
    func updatingPlayCounts(_ counts: [String: Int]) throws -> Self {
        var updated = self
        for (id, count) in counts {
            try Task.checkCancellation()
            updated.tracks[id]?.plays = count
        }
        return updated
    }

    func select(_ request: LibraryBrowseRequest) throws -> LibraryBrowseSelection {
        try Task.checkCancellation()
        switch request.kind {
        case .songs: return try selectSongs(request)
        case .albums: return try selectAlbums(request)
        case .artists: return try selectArtists(request)
        case .album: return try selectAlbum(request)
        case .recentlyAdded: return try selectRecentlyAdded(request)
        case .genre: return try selectGenre(request)
        }
    }

    private func selectRecentlyAdded(_ request: LibraryBrowseRequest) throws -> LibraryBrowseSelection {
        var sorted = request
        sorted.field = "added"
        sorted.descending = true
        var selection = try selectSongs(sorted)
        var calendar = Calendar.autoupdatingCurrent
        if let timeZone = TimeZone(identifier: request.timeZoneID) { calendar.timeZone = timeZone }
        let now = request.groupingDay ?? .now
        let year = calendar.component(.year, from: now)
        var groups: [LibraryRecentPeriod: [String]] = [:]
        var order: [LibraryRecentPeriod] = []
        for (offset, id) in selection.tracks.enumerated() {
            if offset.isMultiple(of: 64) { try Task.checkCancellation() }
            guard let track = tracks[id] else { continue }
            let period = LibraryRecentPeriod(date: track.addedAt, now: now, currentYear: year, calendar: calendar)
            if groups[period] == nil { order.append(period) }
            groups[period, default: []].append(id)
        }
        selection.recentGroups = order.map { ($0, groups[$0, default: []]) }
        return selection
    }

    private func selectGenre(_ request: LibraryBrowseRequest) throws -> LibraryBrowseSelection {
        var matches: [String] = []
        for (offset, id) in trackIDs.enumerated() {
            if offset.isMultiple(of: 64) { try Task.checkCancellation() }
            guard let track = tracks[id] else { continue }
            if track.genre == request.genreName || track.title.contains(request.genreName)
                || track.albumName.contains(request.genreName) { matches.append(id) }
        }
        return LibraryBrowseSelection(tracks: matches.isEmpty ? trackIDs : matches)
    }

    private func selectAlbum(_ request: LibraryBrowseRequest) throws -> LibraryBrowseSelection {
        guard let id = request.selectedAlbumID, let ids = albumTracks[id] else { return LibraryBrowseSelection() }
        var matches: [String] = []
        for (index, trackID) in ids.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            if tracks[trackID]?.matches(request.query) == true { matches.append(trackID) }
        }
        // The hero and full-album sources retain the complete group while
        // searching only filters the displayed/playable queue, as before.
        return LibraryBrowseSelection(tracks: matches, albums: [(id, ids)], fullAlbums: [id: fullAlbums[id] ?? []])
    }

    private func selectSongs(_ request: LibraryBrowseRequest) throws -> LibraryBrowseSelection {
        var rows: [LibraryBrowseTrackValue] = []
        for (index, id) in trackIDs.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            guard let track = tracks[id], (!request.favoritesOnly || track.favorite), track.matches(request.query) else { continue }
            rows.append(track)
        }
        if request.field != "title" || request.descending {
            rows.sort { lhs, rhs in
                let order: ComparisonResult
                switch request.field {
                case "artist": order = lhs.artist.localizedStandardCompare(rhs.artist)
                case "album": order = lhs.albumName.localizedStandardCompare(rhs.albumName)
                case "duration": order = Self.compare(lhs.duration, rhs.duration)
                case "plays": order = Self.compare(lhs.plays, rhs.plays)
                case "added": order = Self.compare(lhs.addedAt, rhs.addedAt)
                case "favorite": order = Self.compare(lhs.favorite ? 1 : 0, rhs.favorite ? 1 : 0)
                default: order = lhs.title.localizedStandardCompare(rhs.title)
                }
                if order == .orderedSame { return Self.titleOrder(lhs, rhs) }
                return order == (request.descending ? .orderedDescending : .orderedAscending)
            }
        }
        return LibraryBrowseSelection(tracks: rows.map(\.id))
    }

    private func selectAlbums(_ request: LibraryBrowseRequest) throws -> LibraryBrowseSelection {
        var rows: [LibraryBrowseAlbumValue] = []
        for (index, id) in albumIDs.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            guard let album = albums[id], !request.favoritesOnly || album.favorite else { continue }
            guard request.query.isEmpty || MusicDisplayText.matches(album.title, query: request.query)
                    || MusicDisplayText.matches(album.artist, query: request.query) else { continue }
            rows.append(album)
        }
        if request.field != "title" || request.descending {
            rows.sort { lhs, rhs in
                let order: ComparisonResult
                switch request.field {
                case "artist": order = lhs.artist.localizedStandardCompare(rhs.artist)
                case "releaseDate": order = Self.compare(lhs.releaseDate, rhs.releaseDate)
                default: order = lhs.title.localizedStandardCompare(rhs.title)
                }
                return order == .orderedSame ? lhs.id < rhs.id
                    : order == (request.descending ? .orderedDescending : .orderedAscending)
            }
        }
        return LibraryBrowseSelection(albums: rows.map { ($0.id, albumTracks[$0.id] ?? []) }, fullAlbums: fullAlbums)
    }

    private func selectArtists(_ request: LibraryBrowseRequest) throws -> LibraryBrowseSelection {
        var rows: [LibraryBrowseArtistValue] = []
        for (index, id) in artistIDs.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            guard let artist = artists[id], !request.favoritesOnly || artist.favorite else { continue }
            guard request.query.isEmpty || MusicDisplayText.matches(artist.name, query: request.query)
                    || artistTracks[id, default: []].contains(where: { tracks[$0]?.matches(request.query) == true }) else { continue }
            rows.append(artist)
        }
        if request.field != "name" || request.descending {
            rows.sort { lhs, rhs in
                let order = request.field == "trackCount"
                    ? Self.compare(artistTracks[lhs.id, default: []].count, artistTracks[rhs.id, default: []].count)
                    : lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id < rhs.id
                    : order == (request.descending ? .orderedDescending : .orderedAscending)
            }
        }
        let selected = rows.first { $0.id == request.selectedArtistID }
        let favorites = request.favoritesOnly ? Set(rows.flatMap { artistTracks[$0.id, default: []] }) : nil
        let candidates = selected.map { artistTracks[$0.id, default: []] }
            ?? trackIDs.filter { favorites?.contains($0) ?? true }
        let matchesArtist = selected.map { MusicDisplayText.matches($0.name, query: request.query) } == true
        var visible: [LibraryBrowseTrackValue] = []
        for (index, id) in candidates.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            if let track = tracks[id], matchesArtist || track.matches(request.query) { visible.append(track) }
        }
        let grouped = Dictionary(grouping: visible, by: { $0.album.id }).map { id, tracks in
            (id: id, tracks: tracks.sorted(by: Self.albumTrackOrder))
        }.sorted {
            Self.textOrder($0.tracks.first?.album.title ?? "", $1.tracks.first?.album.title ?? "", lhsID: $0.id, rhsID: $1.id)
        }
        try Task.checkCancellation()
        return LibraryBrowseSelection(tracks: visible.map(\.id), albums: grouped.map { ($0.id, $0.tracks.map(\.id)) },
                                      artists: rows.map(\.id), selectedArtistID: selected?.id,
                                      fullAlbums: Dictionary(uniqueKeysWithValues: grouped.map { ($0.id, Self.fullAlbums(in: $0.tracks)) }))
    }

    private static func fullAlbums(in tracks: [LibraryBrowseTrackValue]) -> [MusicAlbumSnapshot] {
        guard let first = tracks.first else { return [] }
        var seen = Set<CatalogEntityID>()
        var result: [MusicAlbumSnapshot] = []
        for track in tracks {
            for snapshot in track.fullAlbums where seen.insert(snapshot.id).inserted {
                result.append(MusicAlbumSnapshot(source: snapshot.source, providerID: snapshot.providerID,
                    title: first.album.title, artists: snapshot.artists, artworkURL: snapshot.artworkURL,
                    releaseDate: snapshot.releaseDate))
            }
        }
        return CatalogSourcePriority.ordered(result, by: \.source)
    }

    private static func titleOrder(_ lhs: LibraryBrowseTrackValue, _ rhs: LibraryBrowseTrackValue) -> Bool {
        textOrder(lhs.title, rhs.title, lhsID: lhs.modelID.uuidString, rhsID: rhs.modelID.uuidString)
    }
    private static func albumTrackOrder(_ lhs: LibraryBrowseTrackValue, _ rhs: LibraryBrowseTrackValue) -> Bool {
        if lhs.disc != rhs.disc { return lhs.disc < rhs.disc }
        if lhs.number != rhs.number { return lhs.number < rhs.number }
        return titleOrder(lhs, rhs)
    }
    private static func textOrder(_ lhs: String, _ rhs: String, lhsID: String, rhsID: String) -> Bool {
        let result = lhs.localizedStandardCompare(rhs)
        return result == .orderedSame ? lhsID < rhsID : result == .orderedAscending
    }
    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        lhs == rhs ? .orderedSame : (lhs < rhs ? .orderedAscending : .orderedDescending)
    }
}

nonisolated enum LibraryRecentPeriod: Hashable, Sendable {
    case today
    case currentYear(Int)
    case year(Int)

    init(date: Date, now: Date, currentYear: Int, calendar: Calendar) {
        if calendar.isDate(date, inSameDayAs: now) { self = .today; return }
        let year = calendar.component(.year, from: date)
        self = year == currentYear ? .currentYear(year) : .year(year)
    }

    var title: String {
        switch self {
        case .today: "今天"
        case .currentYear: "今年"
        case .year(let year): String(year)
        }
    }
}
