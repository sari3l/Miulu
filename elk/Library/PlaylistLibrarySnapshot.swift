import Foundation
import Observation
import SwiftData

/// Compatibility display snapshot. All source membership comes from immutable DTOs.
struct PlaylistLibrarySnapshot {
    var tracks: [Track] = []
    var addedDates: [String: Date] = [:]
    var albums: [LibraryAlbumGroup] = []
    var artists: [LibraryArtistGroup] = []
    var recentlyAddedTracks: [Track] = []
    var recentlyAddedAlbums: [LibraryAlbumGroup] = []

    /// Display-only compatibility utility; persistent inputs are never accepted.
    @MainActor static func albums(in tracks: [Track]) -> [LibraryAlbumGroup] {
        var groups: [String: [Track]] = [:]
        for track in tracks { groups[LibraryAlbumGroup.key(track), default: []].append(track) }
        return groups.map { id, tracks in
            LibraryAlbumGroup(id: id, tracks: tracks.sorted {
                if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            })
        }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

struct LibraryArtistGroup: Identifiable {
    let id: String
    let name: String
    let sourceArtworkURL: String?
    let record: LibraryArtistValue?
    var artworkURL: String? { record?.artworkURL ?? sourceArtworkURL }
    var tracks: [Track]
}

struct LibraryAlbumGroup: Identifiable {
    let id: String
    let tracks: [Track]
    var album: Album? { tracks.first?.album }
    var title: String { album?.name ?? tracks.first?.albumName.nonempty ?? "未知专辑" }
    var artistName: String { MusicDisplayText.simplified(album?.artistName ?? tracks.first?.artistName ?? "未知艺人") }
    var artworkURL: String? { album?.displayValue?.artworkURL ?? album?.pictureID ?? tracks.first?.coverURL }
    var details: String { [album?.genreName ?? "", album?.yearText ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") }

    static func key(_ track: Track) -> String {
        if let value = track.displayValue {
            return value.albumID?.uuidString
                ?? "\(track.sourceRaw):album-name:\(value.albumName):\(track.artistName)"
        }
        return LibraryIdentityKey.albumGroupKey(track)
    }

    @MainActor var fullAlbums: [MusicAlbumSnapshot] {
        if let record = album?.displayValue {
            return record.providerIDs.map { id in
                MusicAlbumSnapshot(source: id.source, providerID: id.providerID, title: record.title,
                    artworkURL: record.artworkURL, releaseDate: record.releaseDate)
            }
        }
        var seen = Set<CatalogEntityID>()
        let variants = tracks.flatMap { $0.playbackVariants }
        let albums: [MusicAlbumSnapshot] = variants.compactMap { track in
            guard track.source != .mock,
                  let providerID = track.album?.providerID ?? track.albumID,
                  !providerID.hasPrefix("display:") else { return nil }
            let snapshot = MusicAlbumSnapshot(
                source: track.source, providerID: providerID, title: title,
                artists: track.artists.map {
                    MusicArtistSnapshot(source: $0.source, providerID: $0.providerID, name: $0.name, artworkURL: $0.artworkURL)
                }, artworkURL: track.coverURL
            )
            guard seen.insert(snapshot.id).inserted else { return nil }
            return snapshot
        }
        return CatalogSourcePriority.ordered(albums, by: \.source)
    }

}

private extension String {
    var nonempty: String? { isEmpty ? nil : self }
}

func libraryTrackMatches(_ track: Track, query: String) -> Bool {
    let term = MusicDisplayText.simplified(query.trimmingCharacters(in: .whitespacesAndNewlines))
    return term.isEmpty || [track.name, track.artistName, track.albumName, track.genreName]
        .contains { MusicDisplayText.simplified($0).localizedStandardContains(term) }
}

extension Track {
    var libraryPlayCount: Int {
        if let value = displayValue { return value.playCount }
        if let record = identityRecord, !record.title.isEmpty { return record.playCount }
        return (identityRecord?.variants ?? [self]).reduce(0) { $0 + $1.playCount }
    }
    @MainActor var playbackVariants: [Track] {
        if let value = displayValue {
            let snapshot = LibraryReadSnapshot(tracks: [value], albums: [album?.displayValue].compactMap { $0 },
                artists: artists.compactMap(\.displayValue))
            return value.providerReferences.map { value.projection(in: snapshot, reference: $0) }
        }
        if let record = entityRecord { return record.providerReferences.map { record.projection(reference: $0) } }
        return CatalogSourcePriority.ordered(localRecord?.variants ?? [self], by: \.source)
    }
}

/// Legacy callers can request the same DTO-backed index without owning models.
@MainActor @Observable
final class PlaylistLibraryCache {
    private let browse = LibraryBrowseCache()
    private(set) var buildCount = 0
    var isInvalidated: Bool { browse.index == nil }
    func invalidateAfterExternalCommit() { browse.invalidateAfterExternalCommit() }

    func snapshot(context: ModelContext) async -> PlaylistLibrarySnapshot? {
        guard await browse.load(in: context), let index = browse.index else { return nil }
        let version = browse.version
        let worker = Task.detached(priority: .userInitiated) {
            let request = LibraryBrowseRequest(kind: .songs, field: "added", descending: true)
            let recentTracks = try index.select(request).tracks
            let recentAlbums = index.albumIDs.sorted {
                let lhs = index.albumTracks[$0, default: []].compactMap { index.tracks[$0]?.addedAt }.max() ?? .distantPast
                let rhs = index.albumTracks[$1, default: []].compactMap { index.tracks[$0]?.addedAt }.max() ?? .distantPast
                return lhs == rhs ? $0 < $1 : lhs > rhs
            }
            return (recentTracks, recentAlbums)
        }
        do {
            let (recentTracks, recentAlbums) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            var result = PlaylistLibrarySnapshot(), albums: [String: LibraryAlbumGroup] = [:]
            var budget = LibraryBrowseBudget()
            for id in index.trackIDs {
                if let track = browse.tracks[id] { result.tracks.append(track) }
                result.addedDates[id] = index.tracks[id]?.addedAt
                try await budget.checkpoint()
            }
            for id in index.albumIDs {
                var tracks: [Track] = []
                for trackID in index.albumTracks[id, default: []] {
                    if let track = browse.tracks[trackID] { tracks.append(track) }
                    try await budget.checkpoint()
                }
                let group = LibraryAlbumGroup(id: id, tracks: tracks)
                albums[id] = group; result.albums.append(group)
            }
            for id in index.artistIDs {
                guard let value = index.artists[id] else { continue }
                var tracks: [Track] = []
                for trackID in index.artistTracks[id, default: []] {
                    if let track = browse.tracks[trackID] { tracks.append(track) }
                    try await budget.checkpoint()
                }
                result.artists.append(.init(id: id, name: value.name, sourceArtworkURL: value.artwork,
                    record: browse.artistRecords[id], tracks: tracks))
            }
            for id in recentTracks {
                if let track = browse.tracks[id] { result.recentlyAddedTracks.append(track) }
                try await budget.checkpoint()
            }
            result.recentlyAddedAlbums = recentAlbums.compactMap { albums[$0] }
            guard !Task.isCancelled, browse.version == version, browse.isCurrent(in: context) else { return nil }
            buildCount = browse.buildCount
            return result
        } catch { return nil }
    }

}

/// Pure read-side algorithms shared by Home, browse, cards and CarPlay. Nothing
/// here reaches a SwiftData context or persistent model relationship.
nonisolated enum LibraryReadDerivation {
    struct Selection: Sendable {
        let entries: [String: LibraryEntryValue]
        let values: [LibraryBrowseTrackValue]
    }

    static func preferredEntries(_ snapshot: LibraryReadSnapshot, favoritesOnly: Bool = false) throws
        -> (entries: [String: LibraryEntryValue], dates: [String: Date]) {
        var selected: [String: LibraryEntryValue] = [:]
        var dates: [String: Date] = [:]
        var priorities: [String: Int] = [:]
        for (offset, entry) in snapshot.entries.enumerated() {
            if offset.isMultiple(of: 64) { try Task.checkCancellation() }
            guard let playlistID = entry.playlistID, let playlist = snapshot.playlistsByID[playlistID],
                  favoritesOnly ? playlist.kind == .favorites : (playlist.kind == .playlist || playlist.kind == .favorites),
                  let rawID = entry.recordingID, let recordingID = snapshot.resolve(.track, id: rawID),
                  let track = snapshot.tracksByID[recordingID] else { continue }
            let id = recordingID.uuidString
            let priority = CatalogSourcePriority.weight((entry.providerReference ?? track.providerReferences.first)?.id.source ?? .mock)
            dates[id] = max(dates[id] ?? .distantPast, entry.addedAt)
            if let old = selected[id], let oldPriority = priorities[id],
               oldPriority > priority || (oldPriority == priority &&
                (old.addedAt < entry.addedAt || (old.addedAt == entry.addedAt && old.localID.uuidString < entry.localID.uuidString))) { continue }
            selected[id] = entry; priorities[id] = priority
        }
        if !favoritesOnly {
            for track in snapshot.tracks where track.isExplicitlySaved {
                let id = track.localID.uuidString
                if selected[id] == nil { selected[id] = LibraryEntryValue(savedTrack: track) }
                dates[id] = max(dates[id] ?? .distantPast, track.addedAt)
            }
        }
        return (selected, dates)
    }

    static func library(_ snapshot: LibraryReadSnapshot, favoritesOnly: Bool = false) throws -> Selection {
        let (selected, dates) = try preferredEntries(snapshot, favoritesOnly: favoritesOnly)
        let fallbackAlbums = Dictionary(snapshot.albums.filter { $0.matchKey.hasPrefix("library-group:") }
            .map { (String($0.matchKey.dropFirst("library-group:".count)), $0) }, uniquingKeysWith: { first, _ in first })
        var values: [LibraryBrowseTrackValue] = []
        for (id, entry) in selected {
            try Task.checkCancellation()
            guard let rawID = entry.recordingID, let recordingID = snapshot.resolve(.track, id: rawID),
                  let track = snapshot.tracksByID[recordingID] else { continue }
            values.append(browseValue(track, reference: entry.providerReference, addedAt: dates[id] ?? .distantPast, in: snapshot, fallbackAlbums: fallbackAlbums))
        }
        return Selection(entries: selected, values: values)
    }

    static func artistName(_ track: LibraryTrackValue, in snapshot: LibraryReadSnapshot) -> String {
        let names = track.artistNames.isEmpty ? track.artistIDs.compactMap { snapshot.artistsByID[$0]?.name } : track.artistNames
        if !names.isEmpty { return names.joined(separator: " / ") }
        return track.albumID.flatMap { snapshot.albumsByID[$0]?.artistID }
            .flatMap { snapshot.artistsByID[$0]?.name } ?? "未知艺人"
    }

    static func artist(_ value: LibraryArtistValue, source: CatalogSource? = nil) -> MusicArtistSnapshot {
        let endpoint = value.providerIDs.first { $0.source == source } ?? value.providerIDs.first
        var result = MusicArtistSnapshot(source: endpoint?.source ?? .mock, providerID: endpoint?.providerID ?? "display:\(value.localID)",
            name: value.name, artworkURL: value.artworkURL)
        result.alternateIDs = value.providerIDs.filter { $0 != result.id }
        return result
    }

    static func musicTrack(_ value: LibraryTrackValue, reference: CatalogTrackReference? = nil,
                           in snapshot: LibraryReadSnapshot) -> MusicTrackSnapshot {
        value.catalogSnapshot(reference: reference,
            artists: value.artistIDs.compactMap { snapshot.artistsByID[$0] },
            album: value.albumID.flatMap { snapshot.albumsByID[$0] })
    }

    static func duration(_ track: LibraryTrackValue) -> Double {
        if track.duration.isFinite, track.duration > 0 { return track.duration }
        return track.providerReferences.first { $0.duration.isFinite && $0.duration > 0 }?.duration ?? 0
    }

    static func browseValue(_ track: LibraryTrackValue, reference: CatalogTrackReference?, addedAt: Date,
                            in snapshot: LibraryReadSnapshot,
                            fallbackAlbums: [String: LibraryAlbumValue] = [:]) -> LibraryBrowseTrackValue {
        let endpoint = reference ?? track.providerReferences.first
        let source = endpoint?.id.source ?? .mock
        let artistText = artistName(track, in: snapshot)
        let album = track.albumID.flatMap { snapshot.albumsByID[$0] }
        let albumID = album?.localID.uuidString ?? "\(source.rawValue):album-name:\(track.albumName):\(artistText)"
        let title = album?.title ?? (track.albumName.isEmpty ? "未知专辑" : track.albumName)
        let albumArtist = album?.artistID.flatMap { snapshot.artistsByID[$0]?.name } ?? artistText
        let year = album?.releaseDate.map { String(Calendar.current.component(.year, from: $0)) } ?? ""
        let albumValue = LibraryBrowseAlbumValue(id: albumID, title: title, artist: MusicDisplayText.simplified(albumArtist),
            artwork: album?.artworkURL ?? track.artworkURL,
            details: [album?.genreName ?? "", year].filter { !$0.isEmpty }.joined(separator: " · "),
            releaseDate: album?.releaseDate ?? .distantPast, favorite: (album ?? fallbackAlbums[albumID])?.isFavorite == true,
            origins: Set([album?.localID].compactMap { $0 }))
        let artists: [LibraryBrowseArtistValue] = track.artistIDs.isEmpty
            ? track.artistNames.map { .init(id: "\(source.rawValue):name:\($0)", name: MusicDisplayText.simplified($0), artwork: nil, favorite: false) }
            : track.artistIDs.compactMap { snapshot.artistsByID[$0] }.map {
                .init(id: $0.localID.uuidString, name: MusicDisplayText.simplified($0.name), artwork: $0.artworkURL, favorite: $0.isFavorite)
            }
        let fullAlbums = album?.providerIDs.map { endpoint in
            MusicAlbumSnapshot(source: endpoint.source, providerID: endpoint.providerID, title: title,
                artworkURL: album?.artworkURL ?? track.artworkURL, releaseDate: album?.releaseDate)
        } ?? []
        return LibraryBrowseTrackValue(id: track.localID.uuidString, modelID: track.localID,
            sourceID: "\(source.rawValue):\(endpoint?.playbackID ?? "")", title: track.title, artist: artistText,
            albumName: track.albumName, genre: track.genreName, duration: duration(track), plays: track.playCount,
            addedAt: addedAt, favorite: track.isFavorite, disc: track.discNumber, number: track.trackNumber,
            album: albumValue, artists: artists, fullAlbums: fullAlbums)
    }

    static func relatedArtists(_ ids: [UUID], in snapshot: LibraryReadSnapshot) -> [RelatedArtistValue] {
        var recordings: [UUID: Set<UUID>] = [:]
        var fallback: [String: (artist: MusicArtistSnapshot, recordings: Set<UUID>)] = [:]
        for rawID in ids {
            guard !Task.isCancelled else { return [] }
            guard let id = snapshot.resolve(.track, id: rawID), let track = snapshot.tracksByID[id] else { continue }
            let artistIDs = track.artistIDs.isEmpty
                ? track.albumID.flatMap { snapshot.albumsByID[$0]?.artistID }.map { [$0] } ?? [] : track.artistIDs
            for artistID in artistIDs { recordings[artistID, default: []].insert(id) }
            if artistIDs.isEmpty {
                let source = track.providerReferences.first?.id.source ?? .mock
                for name in track.artistNames where !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let value = RelatedArtistValue.fallback(name: name, source: source)
                    let key = RelatedArtistValue.groupingKey(value)
                    var existing = fallback[key] ?? (value, [])
                    existing.recordings.insert(id); fallback[key] = existing
                }
            }
        }
        let canonical: [RelatedArtistValue] = recordings.compactMap { id, tracks in
            guard let value = snapshot.artistsByID[id] else { return nil }
            let music = artist(value)
            return RelatedArtistValue(id: id.uuidString, artist: music, appearanceCount: tracks.count,
                localArtistID: music.source == .mock ? id : nil)
        }
        let names = fallback.map { RelatedArtistValue(id: $0.key, artist: $0.value.artist, appearanceCount: $0.value.recordings.count) }
        return RelatedArtistValue.sorted(canonical + names)
    }
}
