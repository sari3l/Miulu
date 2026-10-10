// Test-only oracle copied from HEAD before DTO migration. Never used by production.
import Foundation
import Observation
import SwiftData

/// Membership comes from saved playlists, never from cached catalog models.
struct LegacyBrowseSnapshotOracle {
    let tracks: [Track]
    let addedDates: [String: Date]
    let albums: [LegacyBrowseAlbumGroup]
    let artists: [LegacyBrowseArtistGroup]
    let recentlyAddedTracks: [Track]
    let recentlyAddedAlbums: [LegacyBrowseAlbumGroup]

    init(entries: [PlaylistEntry]) {
        // Prefer the release's source policy among saved variants, retaining
        // the earliest entry as the tie-breaker within a source.
        var unique: [String: (track: Track, date: Date, entryID: UUID)] = [:]
        var dates: [String: Date] = [:]
        for entry in entries {
            guard let playlist = entry.playlist,
                  playlist.kind == .playlist || playlist.kind == .favorites,
                  let track = entry.resolvedTrack else { continue }
            let identity = track.libraryIdentity
            let date = entry.addedAt
            let entryID = entry.localID
            if let previous = unique[identity] {
                let priority = CatalogSourcePriority.weight(track.source)
                let previousPriority = CatalogSourcePriority.weight(previous.track.source)
                if priority > previousPriority || (priority == previousPriority &&
                    (date < previous.date || (date == previous.date && entryID.uuidString < previous.entryID.uuidString))) {
                    unique[identity] = (track, date, entryID)
                }
            } else {
                unique[identity] = (track, date, entryID)
            }
            dates[identity] = max(dates[identity] ?? .distantPast, date)
        }
        // Read SwiftData properties once, never from the sorting comparator.
        let rows = unique.map { identity, value in
            (track: value.track, name: value.track.name, id: value.track.localID.uuidString,
             date: dates[identity] ?? .distantPast)
        }
        tracks = rows.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }.map(\.track)
        addedDates = dates
        albums = Self.albums(in: tracks)
        artists = Self.artists(in: tracks)
        recentlyAddedTracks = rows.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }.map(\.track)
        let datedAlbums: [(album: LegacyBrowseAlbumGroup, date: Date)] = albums.map { album in
            let date = album.tracks.compactMap { dates[$0.libraryIdentity] }.max() ?? Date.distantPast
            return (album: album, date: date)
        }
        recentlyAddedAlbums = datedAlbums.sorted {
            $0.date == $1.date ? $0.album.id < $1.album.id : $0.date > $1.date
        }.map(\.album)
    }

    static func albums(in tracks: [Track]) -> [LegacyBrowseAlbumGroup] {
        Dictionary(grouping: tracks, by: { LegacyBrowseAlbumGroup.key($0) }).map { id, tracks in
            LegacyBrowseAlbumGroup(id: id, tracks: tracks.sorted {
                if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            })
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private static func artists(in tracks: [Track]) -> [LegacyBrowseArtistGroup] {
        var groups: [String: LegacyBrowseArtistGroup] = [:]
        var seenTracks: [String: Set<String>] = [:]
        for track in tracks {
            let credits: [(String, String, String?)] = track.artists.isEmpty
                ? track.artistNames.map { ("\(track.sourceRaw):name:\($0)", $0, nil) }
                : track.artists.map { ($0.identityRecord?.localID.uuidString ?? "\($0.sourceRaw):\($0.providerID)", $0.name, $0.artworkURL) }
            for (id, name, artwork) in credits {
                if groups[id] == nil {
                    groups[id] = LegacyBrowseArtistGroup(id: id, name: MusicDisplayText.simplified(name), sourceArtworkURL: artwork, record: track.artists.first { ($0.identityRecord?.localID.uuidString ?? "\($0.sourceRaw):\($0.providerID)") == id }?.identityRecord, tracks: [])
                }
                if seenTracks[id, default: []].insert(track.sourceIdentity).inserted {
                    groups[id]?.tracks.append(track)
                }
            }
        }
        return groups.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct LegacyBrowseArtistGroup: Identifiable {
    let id: String
    let name: String
    let sourceArtworkURL: String?
    let record: LocalArtistRecord?
    var artworkURL: String? { record?.artworkURL ?? sourceArtworkURL }
    var tracks: [Track]
}

struct LegacyBrowseAlbumGroup: Identifiable {
    let id: String
    let tracks: [Track]
    var album: Album? { tracks.first?.album }
    var title: String { album?.name ?? tracks.first?.albumName.oracleNonempty ?? "未知专辑" }
    var artistName: String { MusicDisplayText.simplified(album?.artistName ?? tracks.first?.artistName ?? "未知艺人") }
    var artworkURL: String? { album?.identityRecord?.artworkURL ?? album?.pictureID ?? tracks.first?.coverURL }
    var details: String { [album?.genreName ?? "", album?.yearText ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") }

    static func key(_ track: Track) -> String {
        if let local = track.album?.identityRecord { return local.localID.uuidString }
        if let album = track.album { return "\(album.sourceRaw):album:\(album.providerID)" }
        if let id = track.albumID, !id.hasPrefix("display:") { return "\(track.sourceRaw):album:\(id)" }
        return "\(track.sourceRaw):album-name:\(track.albumName):\(track.artistName)"
    }

    var fullAlbums: [MusicAlbumSnapshot] {
        if let record = album?.entityRecord {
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


private extension String { var oracleNonempty: String? { isEmpty ? nil : self } }
