import Foundation

/// Shared verbatim by the app and widget extension; no credentials or stream URLs.
nonisolated struct LiveLyricsContent: Codable, Hashable, Sendable {
    let trackID: String
    let title: String
    let artist: String
    let lineID: String
    let line: String
    let secondaryLine: String
    let isPlaying: Bool
    let isPreparing: Bool
    /// A validated App Group cache filename, never image bytes or a remote URL.
    var artworkFileName: String?

    init(trackID: String, title: String, artist: String, lineID: String,
         line: String, secondaryLine: String, isPlaying: Bool, isPreparing: Bool,
         artworkFileName: String? = nil) {
        self.trackID = Self.bounded(trackID, bytes: 64)
        self.title = Self.bounded(title, bytes: 160)
        self.artist = Self.bounded(artist, bytes: 160)
        self.lineID = Self.bounded(lineID, bytes: 64)
        self.line = Self.bounded(line, bytes: 480)
        self.secondaryLine = Self.bounded(secondaryLine, bytes: 480)
        self.isPlaying = isPlaying
        self.isPreparing = isPreparing
        self.artworkFileName = artworkFileName
    }

    // Bound UTF-8 bytes, not character count: even adversarial Unicode and JSON
    // escaping must fit ActivityKit's 4 KB combined attributes/content limit.
    private static func bounded(_ value: String, bytes limit: Int) -> String {
        let clean = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let text = String(String.UnicodeScalarView(clean))
        var bytes = Array(text.utf8.prefix(limit))
        while String(bytes: bytes, encoding: .utf8) == nil { bytes.removeLast() }
        return String(decoding: bytes, as: UTF8.self)
    }
}

#if os(iOS)
import ActivityKit

nonisolated struct LyricsActivityAttributes: ActivityAttributes {
    typealias ContentState = LiveLyricsContent
    let sessionID: UUID
}
#endif
