import Foundation

/// Preserve recent-first membership, then shuffle only when playback starts.
enum HomeListeningQueue {
    static func tracks<Library: Sequence>(recent: [Track], library: Library) -> [Track] where Library.Element == Track {
        var seen = Set<String>()
        var result: [Track] = []
        func append(_ track: Track) {
            let playbackID = track.playbackID.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = playbackID.isEmpty ? track.localID.uuidString : "\(track.source.rawValue):\(playbackID)"
            if seen.insert(key).inserted { result.append(track) }
        }
        for track in recent {
            append(track)
            if result.count == 100 { return result }
        }
        // The library may be a lazy projection. Stop before building models the
        // queue cannot use, even for very large libraries.
        for track in library {
            append(track)
            if result.count == 100 { break }
        }
        return result
    }
}
