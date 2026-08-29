import Foundation

/// Catalog-only Joox integration. It intentionally has no account, Keychain,
/// login, or official playback capability.
actor JooxMusicService: MusicCatalogSourceService {
    static let shared = JooxMusicService()

    nonisolated let source: CatalogSource = .joox
    private let client: PyncmdClient

    init(client: PyncmdClient = .shared) {
        self.client = client
    }

    func search(_ query: String, limit: Int) async throws -> [CatalogSearchTrack] {
        let items = try await client.search(query, source: .joox, limit: limit)
        return items.map {
            CatalogSearchTrack(
                source: .joox,
                catalogID: $0.id,
                // `url_id` is deprecated by pyncmd. Playback must use `id`.
                playbackID: $0.id,
                title: $0.name,
                artists: $0.artists,
                album: $0.album,
                pictureID: $0.pictureID,
                lyricID: $0.lyricID,
                duration: $0.duration
            )
        }
    }

    func stream(id: String, bitrate: Int = 999) async throws -> PyncmdAudio {
        try await client.stream(source: .joox, id: id, bitrate: bitrate)
    }

    func artworkURL(id: String, size: Int = 500) async throws -> URL {
        try await client.artwork(source: .joox, id: id, size: size)
    }

    func lyrics(id: String) async throws -> PyncmdLyrics {
        try await client.lyrics(source: .joox, id: id)
    }
}
