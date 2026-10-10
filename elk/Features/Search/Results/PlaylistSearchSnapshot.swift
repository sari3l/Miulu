import Foundation

nonisolated struct PlaylistSearchSnapshot: Equatable, Sendable {
    struct TrackText: Equatable, Sendable {
        let title: String
        let artist: String
        let album: String
    }
    let id: UUID
    let name: String
    let description: String
    let tracks: [TrackText]

    func matches(_ query: String) -> Bool {
        name.localizedCaseInsensitiveContains(query) || description.localizedCaseInsensitiveContains(query)
            || tracks.contains {
                MusicDisplayText.matches($0.title, query: query)
                    || MusicDisplayText.matches($0.artist, query: query)
                    || $0.album.localizedCaseInsensitiveContains(query)
            }
    }
}
