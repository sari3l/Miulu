import Foundation
import SwiftData

@MainActor
enum CatalogSearchImporter {
    static func track(
        from result: MusicTrackSnapshot,
        in context: ModelContext
    ) throws -> Track {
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
            existing.duration = result.duration
            existing.pictureID = result.artworkReference
            existing.albumID = result.albumSnapshot?.providerID
            existing.albumName = result.album
            existing.lyricID = result.lyricID
            existing.album = album
            existing.artists = artists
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
        return track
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
            return artist
        }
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
