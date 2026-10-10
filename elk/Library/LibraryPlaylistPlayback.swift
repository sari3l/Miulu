import Foundation
import SwiftData

@MainActor
enum LibraryPlaylistPlayback {
    static func tracks(in playlist: LibraryPlaylistValue, context: ModelContext) async throws -> [Track] {
        let presentation = PlaylistTrackPresentation()
        for _ in 0..<3 {
            try Task.checkCancellation()
            await presentation.load(playlistID: playlist.localID, context: context)
            try Task.checkCancellation()
            if presentation.isCurrentSource(playlistID: playlist.localID, context: context) { return presentation.tracks }
            await Task.yield()
        }
        throw PlaybackPreparationError.playlistChanged
    }

    private enum PlaybackPreparationError: LocalizedError {
        case playlistChanged
        var errorDescription: String? { "播放列表正在更新，请稍后重试" }
    }
}
