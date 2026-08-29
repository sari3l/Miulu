import Foundation
import SwiftData

@MainActor
enum CatalogSearchImporter {
    static func track(
        from result: CatalogSearchTrack,
        in context: ModelContext
    ) throws -> Track {
        let sourceKey = "\(result.source.rawValue):track:\(result.playbackID)"
        let descriptor = FetchDescriptor<Track>(
            predicate: #Predicate { $0.sourceKey == sourceKey }
        )
        let artists = try artistModels(from: result, in: context)

        if let existing = try context.fetch(descriptor).first {
            existing.title = result.title
            existing.duration = result.duration
            existing.artworkSeed = result.title
            existing.artworkURL = result.directArtworkURL
            existing.artists = artists
            existing.isInLibrary = false
            return existing
        }

        let track = Track(
            source: result.source,
            externalID: result.playbackID,
            title: result.title,
            duration: result.duration,
            artworkSeed: result.title,
            artworkURL: result.directArtworkURL,
            isInLibrary: false,
            artists: artists
        )
        context.insert(track)
        return track
    }

    private static func artistModels(
        from result: CatalogSearchTrack,
        in context: ModelContext
    ) throws -> [Artist] {
        try result.artists.enumerated().map { index, name in
            // The public search response has no provider artist id. Keep the
            // fallback track-scoped so equal display names are never conflated.
            let externalID = "search-track:\(result.playbackID):artist:\(index)"
            let sourceKey = "\(result.source.rawValue):artist:\(externalID)"
            let descriptor = FetchDescriptor<Artist>(
                predicate: #Predicate { $0.sourceKey == sourceKey }
            )
            if let existing = try context.fetch(descriptor).first {
                existing.name = name
                return existing
            }

            let artist = Artist(
                source: result.source,
                externalID: externalID,
                name: name,
                isInLibrary: false
            )
            context.insert(artist)
            return artist
        }
    }
}
