import Foundation
import SwiftData

@MainActor
enum CatalogSearchImporter {
    enum ImportError: LocalizedError {
        case mismatchedSource
        var errorDescription: String? { "音乐信息的来源不一致，请重新加载。" }
    }
    static func track(
        from result: MusicTrackSnapshot,
        in context: ModelContext
    ) throws -> Track {
        guard result.artistSnapshots.allSatisfy({ $0.source == result.source }),
              result.albumSnapshot.map({ $0.source == result.source }) ?? true else {
            throw ImportError.mismatchedSource
        }
        let sourceRaw = result.source.rawValue
        let playbackID = result.playbackID
        let descriptor = FetchDescriptor<Track>(
            predicate: #Predicate {
                $0.sourceRaw == sourceRaw && $0.playbackID == playbackID
            }
        )
        let artists = try artistModels(from: result, in: context)
        let album = try albumModel(
            from: result,
            artists: artists,
            in: context
        )

        if let existing = try context.fetch(descriptor).first {
            existing.providerID = result.catalogID
            existing.providerType = result.providerType
            existing.name = result.title
            existing.artistNames = result.artists
            if result.duration.isFinite && result.duration > 0 { existing.duration = result.duration }
            existing.pictureID = result.artworkReference
            existing.albumID = result.albumSnapshot?.providerID
            existing.albumName = result.album
            existing.lyricID = result.lyricID
            existing.album = album
            existing.artists = artists
            try attachIdentity(to: existing, snapshot: result, in: context)
            return existing
        }

        let track = Track(
            source: result.source,
            providerID: result.catalogID,
            playbackID: result.playbackID,
            providerType: result.providerType,
            name: result.title,
            artistNames: result.artists,
            albumID: result.albumSnapshot?.providerID,
            albumName: result.album,
            pictureID: result.artworkReference,
            lyricID: result.lyricID,
            duration: result.duration,
            isInLibrary: false,
            album: album,
            artists: artists
        )
        context.insert(track)
        try attachIdentity(to: track, snapshot: result, in: context)
        return track
    }

    /// Unplayed queue entries stay in memory. SwiftData materialization happens
    /// for the selected recording only, not for every result on every click.
    static func transientTrack(from result: MusicTrackSnapshot) -> Track {
        let track = Track(source: result.source, providerID: result.catalogID, playbackID: result.playbackID,
              providerType: result.providerType, name: result.title, artistNames: result.artists,
              albumID: result.albumSnapshot?.providerID, albumName: result.album,
              pictureID: result.artworkReference, lyricID: result.lyricID,
              duration: result.duration, isInLibrary: false)
        track.pendingCatalogSnapshotData = try? JSONEncoder().encode(result)
        return track
    }

    static func materialize(_ track: Track, in context: ModelContext) throws -> Track {
        guard track.modelContext == nil else { return track }
        if let data = track.pendingCatalogSnapshotData {
            return try self.track(from: JSONDecoder().decode(MusicTrackSnapshot.self, from: data), in: context)
        }
        return try self.track(from: MusicTrackSnapshot(
            source: track.source, catalogID: track.providerID, playbackID: track.playbackID,
            providerType: track.providerType, title: track.name, artists: track.artistNames,
            album: track.albumName, pictureID: track.pictureID, lyricID: track.lyricID,
            duration: track.duration,
            albumSnapshot: track.albumID.map { MusicAlbumSnapshot(source: track.source, providerID: $0, title: track.albumName) }
        ), in: context)
    }

    private static func attachIdentity(to track: Track, snapshot: MusicTrackSnapshot, in context: ModelContext) throws {
        try UnifiedRecordingStore.attach(track, snapshot: snapshot, in: context)
    }

    private static func artistModels(
        from result: MusicTrackSnapshot,
        in context: ModelContext
    ) throws -> [Artist] {
        try result.artistSnapshots.enumerated().map { index, snapshot in
            // Display fallback identifiers are only good enough for transient
            // navigation. Keep them track-scoped in SwiftData so equal display
            // names are never persisted as one artist accidentally.
            let providerID = snapshot.providerID.hasPrefix("display:")
                ? "search-track:\(result.playbackID):artist:\(index)"
                : snapshot.providerID
            let sourceRaw = result.source.rawValue
            let descriptor = FetchDescriptor<Artist>(
                predicate: #Predicate {
                    $0.sourceRaw == sourceRaw && $0.providerID == providerID
                }
            )
            if let existing = try context.fetch(descriptor).first {
                existing.name = snapshot.name
                if let artworkURL = snapshot.artworkURL {
                    existing.pictureID = artworkURL
                }
                try attachArtistIdentity(to: existing, snapshot: snapshot, in: context)
                return existing
            }

            let artist = Artist(
                source: result.source,
                providerID: providerID,
                name: snapshot.name,
                pictureID: snapshot.artworkURL,
                isInLibrary: false
            )
            context.insert(artist)
            try attachArtistIdentity(to: artist, snapshot: snapshot, in: context)
            return artist
        }
    }

    private static func attachArtistIdentity(to artist: Artist, snapshot: MusicArtistSnapshot, in context: ModelContext) throws {
        let key = UnifiedCatalogIdentity.artistCreditKey(snapshot.name)
        let ids = Set(snapshot.providerIDs.filter { !$0.providerID.hasPrefix("display:") })
        guard !ids.isEmpty else { return }
        let candidates = try context.fetch(FetchDescriptor<LocalArtistRecord>(predicate: #Predicate { $0.matchKey == key }))
        let matching = candidates.filter { record in
            let saved = (record.providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogEntityID].self, from: $0) } ?? [])
                + record.variants.map { CatalogEntityID(source: $0.source, kind: .artist, providerID: $0.providerID) }
            return !ids.isDisjoint(with: saved)
        }
        let record = artist.localRecord ?? matching.first ?? LocalArtistRecord(matchKey: key)
        if record.modelContext == nil { context.insert(record) }
        record.matchKey = key
        var mappings = ids
        for linked in [record] + matching {
            mappings.formUnion(linked.providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogEntityID].self, from: $0) } ?? [])
            mappings.formUnion(linked.variants.map { CatalogEntityID(source: $0.source, kind: .artist, providerID: $0.providerID) })
            guard linked !== record else { continue }
            record.isFavorite = record.isFavorite || linked.isFavorite
            for variant in linked.variants {
                variant.localRecord = record
                if !record.variants.contains(where: { $0.localID == variant.localID }) { record.variants.append(variant) }
            }
            context.delete(linked)
        }
        artist.localRecord = record
        if !record.variants.contains(where: { $0.localID == artist.localID }) { record.variants.append(artist) }
        if record.artworkURL == nil { record.artworkURL = snapshot.artworkURL }
        let data = try JSONEncoder().encode(mappings.sorted { UnifiedCatalogIdentity.key($0) < UnifiedCatalogIdentity.key($1) })
        if record.providerReferencesData != data { record.providerReferencesData = data }
    }

    private static func albumModel(
        from result: MusicTrackSnapshot,
        artists: [Artist],
        in context: ModelContext
    ) throws -> Album? {
        guard let snapshot = result.albumSnapshot,
              !snapshot.providerID.hasPrefix("display:")
        else {
            return nil
        }

        let sourceRaw = result.source.rawValue
        let providerID = snapshot.providerID
        let descriptor = FetchDescriptor<Album>(
            predicate: #Predicate {
                $0.sourceRaw == sourceRaw && $0.providerID == providerID
            }
        )
        let artworkURL = snapshot.artworkURL ?? result.artworkReference
        if let existing = try context.fetch(descriptor).first {
            existing.name = snapshot.title
            if let artworkURL {
                existing.pictureID = artworkURL
            }
            if existing.artist == nil {
                existing.artist = artists.first
            }
            return existing
        }

        let album = Album(
            source: result.source,
            providerID: providerID,
            name: snapshot.title,
            pictureID: artworkURL,
            isInLibrary: false,
            artist: artists.first
        )
        context.insert(album)
        return album
    }
}
