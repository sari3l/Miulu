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

        if let existing = try context.fetch(descriptor).first {
            existing.providerID = result.catalogID
            existing.name = result.title
            existing.artistNames = result.artists
            existing.duration = result.duration
            existing.pictureID = result.artworkReference
            existing.albumName = result.album
            existing.lyricID = result.lyricID
            existing.artists = artists
            return existing
        }

        let track = Track(
            source: result.source,
            providerID: result.catalogID,
            playbackID: result.playbackID,
            name: result.title,
            artistNames: result.artists,
            albumName: result.album,
            pictureID: result.artworkReference,
            lyricID: result.lyricID,
            duration: result.duration,
            isInLibrary: false,
            artists: artists
        )
        context.insert(track)
        return track
    }

    private static func artistModels(
        from result: MusicTrackSnapshot,
        in context: ModelContext
    ) throws -> [Artist] {
        try result.artists.enumerated().map { index, name in
            // The public search response has no provider artist id. Keep the
            // fallback track-scoped so equal display names are never conflated.
            let providerID = "search-track:\(result.playbackID):artist:\(index)"
            let sourceRaw = result.source.rawValue
            let descriptor = FetchDescriptor<Artist>(
                predicate: #Predicate {
                    $0.sourceRaw == sourceRaw && $0.providerID == providerID
                }
            )
            if let existing = try context.fetch(descriptor).first {
                existing.name = name
                return existing
            }

            let artist = Artist(
                source: result.source,
                providerID: providerID,
                name: name,
                isInLibrary: false
            )
            context.insert(artist)
            return artist
        }
    }
}
