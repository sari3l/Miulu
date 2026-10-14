import Foundation

/// Public links contain catalog identity and display metadata, never account or playback credentials.
nonisolated struct MusicContentLink: Hashable, Sendable {
    enum Kind: String, CaseIterable, Sendable { case track, album, artist, playlist, lyrics }
    static let host = "miulu.eonsen.app"
    let kind: Kind
    let source: String
    let identifier: String
    var title: String = ""
    var subtitle: String = ""
    var playbackID: String = ""
    var providerType: Int?
    var lyricID: String = ""
    var albumID: String = ""
    var albumTitle: String = ""
    var artwork: String = ""
    var excerpt: String = ""
    var playsOnOpen: Bool { kind == .lyrics }

    init(kind: Kind, source: String, identifier: String, title: String = "", subtitle: String = "",
         playbackID: String = "", providerType: Int? = nil, lyricID: String = "",
         albumID: String = "", albumTitle: String = "", artwork: String = "", excerpt: String = "") {
        self.kind = kind; self.source = source; self.identifier = identifier
        self.title = Self.displayText(title); self.subtitle = Self.displayText(subtitle); self.playbackID = playbackID
        self.providerType = providerType; self.lyricID = lyricID
        self.albumID = albumID; self.albumTitle = Self.displayText(albumTitle)
        self.artwork = Self.validArtwork(artwork) ? artwork : ""
        self.excerpt = excerpt
    }

    init?(url: URL) {
        guard url.absoluteString.utf8.count <= 8192,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              (parts.scheme == "https" && parts.host == Self.host || parts.scheme == "miulu" && parts.host == "content")
        else { return nil }
        let segments = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 5, segments[0].isEmpty, segments[1] == "v1",
              let kind = Kind(rawValue: String(segments[2])) else { return nil }
        let source = String(segments[3])
        guard let identifier = String(segments[4]).removingPercentEncoding else { return nil }
        guard ["netease", "qq", "joox", "spotify", "appleMusic"].contains(source),
              Self.valid(identifier, limit: 512), !identifier.hasPrefix("display:"), !identifier.hasPrefix("search-track:") else { return nil }
        var values: [String: String] = [:]
        let allowed: Set<String> = ["title", "subtitle", "playback", "type", "lyric", "album", "albumTitle", "artwork", "excerpt"]
        for item in parts.queryItems ?? [] {
            guard allowed.contains(item.name), values[item.name] == nil, let value = item.value,
                  (item.name == "excerpt" ? LyricsShareText.isValid(value) : Self.valid(value, limit: item.name == "artwork" ? 2048 : 512)) else { return nil }
            values[item.name] = value
        }
        guard kind == .lyrics ? values["excerpt"] != nil : values["excerpt"] == nil else { return nil }
        if let type = values["type"], Int(type).map({ (0...Int(Int32.max)).contains($0) }) != true { return nil }
        if let artwork = values["artwork"], !Self.validArtwork(artwork) { return nil }
        self.init(kind: kind, source: source, identifier: identifier,
                  title: values["title"] ?? "", subtitle: values["subtitle"] ?? "",
                  playbackID: values["playback"] ?? "", providerType: values["type"].flatMap(Int.init), lyricID: values["lyric"] ?? "", albumID: values["album"] ?? "",
                  albumTitle: values["albumTitle"] ?? "", artwork: values["artwork"] ?? "", excerpt: values["excerpt"] ?? "")
    }

    var url: URL { makeURL(scheme: "https", host: Self.host) }
    var appURL: URL { makeURL(scheme: "miulu", host: "content") }

    private func makeURL(scheme: String, host: String) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme; parts.host = host
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        parts.percentEncodedPath = "/v1/\(kind.rawValue)/\(source.addingPercentEncoding(withAllowedCharacters: allowed)!)/\(identifier.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        let pairs = [("title", title), ("subtitle", subtitle), ("playback", playbackID), ("type", providerType.map(String.init) ?? ""), ("lyric", lyricID), ("album", albumID), ("albumTitle", albumTitle), ("artwork", artwork), ("excerpt", excerpt)]
        parts.queryItems = pairs.filter { !$0.1.isEmpty }.map { URLQueryItem(name: $0.0, value: $0.1) }
        // Keep routing intact when optional artwork/display metadata makes a link too long.
        for key in ["artwork", "albumTitle", "subtitle", "title"] where parts.url!.absoluteString.utf8.count > 8192 {
            parts.queryItems?.removeAll { $0.name == key }
        }
        return parts.url!
    }
    private static func displayText(_ value: String) -> String {
        var result = ""
        for character in value {
            let text = String(character)
            if text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) { continue }
            guard result.utf8.count + text.utf8.count <= 512 else { break }
            result.append(character)
        }
        return result
    }
    private static func validArtwork(_ value: String) -> Bool {
        guard valid(value, limit: 2048), let parts = URLComponents(string: value), parts.scheme == "https",
              parts.host?.isEmpty == false, parts.user == nil, parts.password == nil else { return false }
        return true
    }
    private static func valid(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= limit && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}
