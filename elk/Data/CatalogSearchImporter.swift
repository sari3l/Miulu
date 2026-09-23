import Foundation
import SwiftData

@MainActor
enum CatalogSearchImporter {
    enum ImportError: LocalizedError {
        case mismatchedSource
        var errorDescription: String? { "音乐信息的来源不一致，请重新加载。" }
    }

    static func track(from result: MusicTrackSnapshot, in context: ModelContext) throws -> Track {
        guard result.artistSnapshots.allSatisfy({ $0.source == result.source }),
              result.albumSnapshot.map({ $0.source == result.source }) ?? true else {
            throw ImportError.mismatchedSource
        }
        let record = try LocalEntityStore.track(result, in: context)
        return record.projection(reference: result.providerReferences.first { $0.searchID == result.id })
    }

    /// Browse and queue entries stay in memory. Only an explicit library or
    /// playback action persists one entity and the mappings already known.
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
        if let record = track.entityRecord, record.modelContext === context { return track }
        if track.modelContext != nil { return track }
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
}
