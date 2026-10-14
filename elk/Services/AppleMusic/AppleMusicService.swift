import Foundation
import MusicKit

/// Provider values enter the existing catalog, library and playback services.
nonisolated struct AppleMusicService: MusicCategorizedSearchSourceService, MusicNativePlaybackService,
    MusicSystemAccountService, MusicAccountPlaylistMutationService {
    static let shared = AppleMusicService()
    let source = CatalogSource.appleMusic
    private init() {}

    func restoreSystemAccount() async throws -> MusicSourceAccount? {
        try await AppleMusicLibraryClient.shared.account()
    }

    func playlists(for account: MusicSourceAccount) async throws -> [MusicPlaylistSnapshot] {
        try await AppleMusicLibraryClient.shared.playlists(for: account)
    }

    func playlistTracks(id: String) async throws -> [MusicTrackSnapshot] {
        guard let account = try await restoreSystemAccount() else { throw MusicServiceError.loginRequired }
        return try await playlistTracks(id: id, ownerAccountID: account.id)
    }

    func playlistTracks(id: String, ownerAccountID: String) async throws -> [MusicTrackSnapshot] {
        try await AppleMusicLibraryClient.shared.tracks(id: id, owner: ownerAccountID)
    }

    func playlistMutationContext(ownerAccountID: String) async throws -> MusicPlaylistMutationContext {
        try await AppleMusicLibraryClient.shared.mutationContext(owner: ownerAccountID)
    }

    func validatePlaylistMutationContext(_ context: MusicPlaylistMutationContext) async throws {
        try await AppleMusicLibraryClient.shared.validate(context)
    }

    func addTrack(id: String, to playlistID: String) async throws {
        guard let account = try await restoreSystemAccount() else { throw MusicServiceError.loginRequired }
        let context = try await playlistMutationContext(ownerAccountID: account.id)
        try await addTrack(id: id, providerType: nil, to: playlistID, context: context)
    }

    func addTrack(id: String, providerType: Int?, to playlistID: String, context: MusicPlaylistMutationContext) async throws {
        try await AppleMusicLibraryClient.shared.add(id: id, to: playlistID, context: context)
    }

    func removeTrack(id: String, from playlistID: String) async throws {
        throw MusicServiceError.requestFailed("Apple Music 暂不支持通过 API 移除歌单歌曲，请在系统音乐 App 中编辑")
    }

    func removeTrack(id: String, providerType: Int?, from playlistID: String, context: MusicPlaylistMutationContext) async throws {
        try await validatePlaylistMutationContext(context)
        try await removeTrack(id: id, from: playlistID)
    }

    func nativePlaybackID(for request: CatalogPlaybackRequest) async throws -> String {
        guard request.source == source, !request.playbackID.isEmpty else {
            throw AppleMusicAccessError.songUnavailable
        }
        try AppleMusicAccessError.requireAuthorization()
        return request.playbackID
    }

    /// Preview assets keep ApplicationMusicPlayer's current song and position intact.
    func previewURL(for request: CatalogPlaybackRequest) async throws -> URL {
        let id = try await nativePlaybackID(for: request)
        let song: MusicKit.Song?
        if id.hasPrefix("library:") {
            var query = MusicLibraryRequest<MusicKit.Song>()
            query.filter(matching: \.id, equalTo: MusicItemID(String(id.dropFirst("library:".count))))
            query.limit = 1
            song = try await query.response().items.first
        } else {
            let query = MusicCatalogResourceRequest<MusicKit.Song>(matching: \.id, equalTo: MusicItemID(id))
            song = try await query.response().items.first
        }
        try Task.checkCancellation()
        guard let url = song?.previewAssets?.first?.url else { throw AppleMusicAccessError.songUnavailable }
        return url
    }

    func search(_ query: String, page: Int, limit: Int) async throws -> [MusicTrackSnapshot] {
        try await categorizedSearch(query, page: page, limit: limit).tracks
    }

    func categorizedSearch(_ query: String, page: Int, limit: Int) async throws -> MusicCategorizedSearchResults {
        try AppleMusicAccessError.requireAuthorization()
        let pageSize = min(max(limit, 1), 25)
        var request = MusicCatalogSearchRequest(term: query, types: [MusicKit.Song.self])
        request.limit = pageSize
        request.offset = (max(page, 1) - 1) * pageSize
        let response = try await request.response()
        try Task.checkCancellation()
        let tracks = response.songs.map { song in
            MusicTrackSnapshot(source: .appleMusic, catalogID: song.id.rawValue,
                playbackID: song.id.rawValue, title: song.title,
                artists: [song.artistName], album: song.albumTitle ?? "",
                pictureID: song.artwork?.url(width: 600, height: 600)?.absoluteString,
                lyricID: nil, duration: song.duration ?? 0)
        }
        return MusicCategorizedSearchResults(tracks: tracks, artists: nil, albums: nil,
            trackHasMore: response.songs.hasNextBatch, artistHasMore: false, albumHasMore: false)
    }
}
