import Foundation

/// Only presentation/catalogue data crosses into the extension. Account cookies,
/// playback URLs and the player's resumable state never enter this container.
nonisolated struct MiuluWidgetSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1
    var version = currentVersion
    var updatedAt: Date = .distantPast
    var recent: [MiuluWidgetItem] = []
    var recommendations: [MiuluWidgetItem] = []
    var lyrics: MiuluWidgetLyrics?

    var allItems: [MiuluWidgetItem] {
        recent + recommendations + (lyrics.map { [$0.track] } ?? [])
    }

    func item(id: String) -> MiuluWidgetItem? { allItems.first { $0.id == id } }
}

nonisolated struct MiuluWidgetItem: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    var artworkFileName: String?
    let playback: MiuluWidgetPlayback
}

nonisolated enum MiuluWidgetPlayback: Codable, Equatable, Sendable {
    /// Encoded MusicTrackSnapshot values; decoded only by the containing app.
    /// nil array identifies older snapshots. In a new snapshot, a nil element
    /// is an explicitly transient catalog result; a UUID is a durable identity
    /// and must resolve through the library's persisted aliases.
    case tracks(Data, localIDs: [UUID], durableIDs: [UUID?]? = nil)
    case localPlaylist(UUID)
    case localAlbum(UUID)
    case remotePlaylist(source: String, providerID: String)
    case remoteAlbum(source: String, providerID: String)
}

nonisolated struct MiuluWidgetLyrics: Codable, Equatable, Sendable {
    let track: MiuluWidgetItem
    let lines: [String]
    /// Optional so snapshots written before playback-following lyrics remain
    /// readable. Legacy lines are a fallback until the next playback update.
    let frame: MiuluWidgetLyricsFrame?

    init(track: MiuluWidgetItem, lines: [String], frame: MiuluWidgetLyricsFrame? = nil) {
        self.track = track
        self.lines = lines
        self.frame = frame
    }
}

nonisolated struct MiuluWidgetLyricsFrame: Codable, Equatable, Sendable {
    let lineID: String
    /// The preview keeps this identity when it becomes current. Optional for
    /// snapshots produced before per-line (rather than per-pair) animations.
    let nextLineID: String?
    let current: String
    let next: String
    let isPlaying: Bool
    let isPreparing: Bool

    init(lineID: String, nextLineID: String? = nil, current: String, next: String, isPlaying: Bool, isPreparing: Bool) {
        self.lineID = Self.bounded(lineID, bytes: 96)
        self.nextLineID = nextLineID.map { Self.bounded($0, bytes: 96) }
        self.current = Self.bounded(current, bytes: 480)
        self.next = Self.bounded(next, bytes: 480)
        self.isPlaying = isPlaying
        self.isPreparing = isPreparing
    }

    private static func bounded(_ value: String, bytes limit: Int) -> String {
        let singleLine = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let clean = singleLine.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let text = String(String.UnicodeScalarView(clean))
        var bytes = Array(text.utf8.prefix(limit))
        while String(bytes: bytes, encoding: .utf8) == nil { bytes.removeLast() }
        return String(decoding: bytes, as: UTF8.self)
    }
}

nonisolated enum MiuluWidgetLyricMotion {
    static let scrollDuration: TimeInterval = 0.6
    static let revealDuration: TimeInterval = 0.12
    static let minimumReloadInterval: TimeInterval = scrollDuration + revealDuration + 0.08
}

nonisolated enum MiuluWidgetPage: String, CaseIterable, Sendable {
    case home, recent, lyrics
}

/// Navigation and explicit playback use different routes. Opening a widget's
/// background can never be mistaken for permission to restore/play music.
nonisolated enum MiuluWidgetRoute: Equatable, Sendable {
    case open(MiuluWidgetPage)
    case play(itemID: String)

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "miulu", parts.host?.lowercased() == "widget",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.fragment == nil else { return nil }
        let query = parts.queryItems ?? []
        if parts.path == "/open", query.count == 1, query[0].name == "page",
           let raw = query[0].value, let page = MiuluWidgetPage(rawValue: raw) {
            self = .open(page)
        } else if parts.path == "/play", query.count == 1, query[0].name == "item",
                  let id = query[0].value, !id.isEmpty, id.utf8.count <= 1_024,
                  !id.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            self = .play(itemID: id)
        } else { return nil }
    }

    var url: URL {
        var parts = URLComponents()
        parts.scheme = "miulu"
        parts.host = "widget"
        switch self {
        case .open(let page):
            parts.path = "/open"
            parts.queryItems = [URLQueryItem(name: "page", value: page.rawValue)]
        case .play(let id):
            parts.path = "/play"
            parts.queryItems = [URLQueryItem(name: "item", value: id)]
        }
        return parts.url!
    }
}

nonisolated enum MiuluWidgetKind {
    static let recent = "ElkRecentlyPlayed"
    static let recommendations = "ElkRecommendations"
    static let lyrics = "ElkLyrics"
}

/// An atomic file allows the app and extension to read one complete revision.
/// An unavailable App Group is an honest empty state, not a private-container
/// fallback that appears to work only in one process.
nonisolated struct MiuluWidgetSnapshotStore: Sendable {
    static let appGroup = "group.app.eonsen.elk"
    static let maximumSnapshotBytes = 2_000_000
    let directory: URL?

    init(directory: URL? = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: Self.appGroup
    )?.appendingPathComponent("Widgets", isDirectory: true)) {
        self.directory = directory
    }

    func read() -> MiuluWidgetSnapshot {
        guard let url = directory?.appendingPathComponent("snapshot.json"),
              let file = try? FileHandle(forReadingFrom: url) else { return MiuluWidgetSnapshot() }
        defer { try? file.close() }
        // Bound the read itself: an old/corrupt huge file must not first be
        // allocated in full before its size can be rejected.
        guard let data = try? file.read(upToCount: Self.maximumSnapshotBytes + 1),
              data.count <= Self.maximumSnapshotBytes,
              let snapshot = try? JSONDecoder().decode(MiuluWidgetSnapshot.self, from: data),
              snapshot.version == MiuluWidgetSnapshot.currentVersion else { return MiuluWidgetSnapshot() }
        return snapshot
    }

    func write(_ snapshot: MiuluWidgetSnapshot) throws {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= Self.maximumSnapshotBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        let url = directory.appendingPathComponent("snapshot.json")
        try data.write(to: url, options: .atomic)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                             ofItemAtPath: url.path)
        #endif
    }

    func artworkURL(fileName: String?) -> URL? {
        guard let fileName, fileName.count == 68, fileName.hasSuffix(".jpg"),
              fileName.dropLast(4).allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return directory?.appendingPathComponent("Artwork", isDirectory: true).appendingPathComponent(fileName)
    }
}
