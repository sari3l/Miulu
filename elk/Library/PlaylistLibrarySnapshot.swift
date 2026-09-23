import Foundation
import Observation
import SwiftData

/// Membership comes from saved playlists, never from cached catalog models.
struct PlaylistLibrarySnapshot {
    let tracks: [Track]
    let addedDates: [String: Date]
    let albums: [LibraryAlbumGroup]
    let artists: [LibraryArtistGroup]
    let recentlyAddedTracks: [Track]
    let recentlyAddedAlbums: [LibraryAlbumGroup]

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
        let datedAlbums: [(album: LibraryAlbumGroup, date: Date)] = albums.map { album in
            let date = album.tracks.compactMap { dates[$0.libraryIdentity] }.max() ?? Date.distantPast
            return (album: album, date: date)
        }
        recentlyAddedAlbums = datedAlbums.sorted {
            $0.date == $1.date ? $0.album.id < $1.album.id : $0.date > $1.date
        }.map(\.album)
    }

    static func albums(in tracks: [Track]) -> [LibraryAlbumGroup] {
        Dictionary(grouping: tracks, by: { LibraryAlbumGroup.key($0) }).map { id, tracks in
            LibraryAlbumGroup(id: id, tracks: tracks.sorted {
                if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            })
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private static func artists(in tracks: [Track]) -> [LibraryArtistGroup] {
        var groups: [String: LibraryArtistGroup] = [:]
        var seenTracks: [String: Set<String>] = [:]
        for track in tracks {
            let credits: [(String, String, String?)] = track.artists.isEmpty
                ? track.artistNames.map { ("\(track.sourceRaw):name:\($0)", $0, nil) }
                : track.artists.map { ($0.identityRecord?.localID.uuidString ?? "\($0.sourceRaw):\($0.providerID)", $0.name, $0.artworkURL) }
            for (id, name, artwork) in credits {
                if groups[id] == nil {
                    groups[id] = LibraryArtistGroup(id: id, name: MusicDisplayText.simplified(name), sourceArtworkURL: artwork, record: track.artists.first { ($0.identityRecord?.localID.uuidString ?? "\($0.sourceRaw):\($0.providerID)") == id }?.identityRecord, tracks: [])
                }
                if seenTracks[id, default: []].insert(track.sourceIdentity).inserted {
                    groups[id]?.tracks.append(track)
                }
            }
        }
        return groups.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct LibraryArtistGroup: Identifiable {
    let id: String
    let name: String
    let sourceArtworkURL: String?
    let record: LocalArtistRecord?
    var artworkURL: String? { record?.artworkURL ?? sourceArtworkURL }
    var tracks: [Track]
}

struct LibraryAlbumGroup: Identifiable {
    let id: String
    let tracks: [Track]
    var album: Album? { tracks.first?.album }
    var title: String { album?.name ?? tracks.first?.albumName.nonempty ?? "未知专辑" }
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
        if let record = identityRecord, !record.title.isEmpty { return record.playCount }
        return (identityRecord?.variants ?? [self]).reduce(0) { $0 + $1.playCount }
    }
    var libraryIdentity: String { identityRecord?.localID.uuidString ?? sourceIdentity }
    var playbackVariants: [Track] {
        if let record = entityRecord { return record.providerReferences.map { record.projection(reference: $0) } }
        return CatalogSourcePriority.ordered(localRecord?.variants ?? [self], by: \.source)
    }
}

/// Shared across library pages, scoped to one ModelContext. Entry membership is
/// checked separately because inserting/deleting an entry isn't a property edit.
@MainActor
@Observable
final class PlaylistLibraryCache {
    private var revision: UInt64 = 0
    @ObservationIgnored private var cached: PlaylistLibrarySnapshot?
    @ObservationIgnored private var entryIDs = Set<PersistentIdentifier>()
    @ObservationIgnored private weak var context: ModelContext?
    @ObservationIgnored private var invalidation = LibrarySnapshotInvalidation()
    @ObservationIgnored private(set) var buildCount = 0

    func snapshot(entries: [PlaylistEntry], context: ModelContext) -> PlaylistLibrarySnapshot {
        _ = revision
        let ids = Set(entries.map(\.persistentModelID))
        if self.context === context, ids == entryIDs, !invalidation.isInvalid, let cached {
            return cached
        }
        let token = LibrarySnapshotInvalidation()
        let snapshot = withObservationTracking {
            PlaylistLibrarySnapshot(entries: entries)
        } onChange: { [weak self] in
            // Invalidate synchronously, so reads immediately after a mutation
            // cannot reuse stale data. Notify views after the model setter ends.
            token.invalidate()
            Task { @MainActor [weak self] in
                self?.revision &+= 1
            }
        }
        self.context = context
        entryIDs = ids
        invalidation = token
        cached = snapshot
        buildCount += 1
        return snapshot
    }
}

private nonisolated final class LibrarySnapshotInvalidation: @unchecked Sendable {
    private let lock = NSLock()
    private var invalid = false

    var isInvalid: Bool { lock.withLock { invalid } }
    func invalidate() { lock.withLock { invalid = true } }
}
