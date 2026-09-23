import Foundation

/// Preserve recent-first membership, then shuffle only when playback starts.
enum HomeListeningQueue {
    static func tracks(recent: [Track], library: [Track]) -> [Track] {
        var seen = Set<String>()
        return Array((recent + library).filter { track in
            let playbackID = track.playbackID.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = playbackID.isEmpty ? track.localID.uuidString : "\(track.source.rawValue):\(playbackID)"
            return seen.insert(key).inserted
        }.prefix(100))
    }
}
