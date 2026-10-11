import Foundation
import OSLog

/// Snapshot of a catalog track passed into the unlock pipeline.
nonisolated struct UnblockQuery: Sendable {
    let source: CatalogSource
    let playbackID: String
    let title: String
    let artists: [String]
    let album: String
    let duration: TimeInterval

    init(_ track: Track) {
        source = track.source
        playbackID = track.playbackID
        title = track.name
        artists = track.artistNames
        album = track.albumName
        duration = track.duration
    }
}

/// Snapshot used for lyric fallback. A catalog's lyric identifier can differ
/// from its playback identifier, so only fall back to playbackID when lyricID
/// is absent or blank.
nonisolated struct UnblockLyricsQuery: Equatable, Sendable {
    let source: CatalogSource
    let lyricID: String?
    let playbackID: String
    let title: String
    let artists: [String]
    let album: String
    let duration: TimeInterval

    init(source: CatalogSource, lyricID: String?, playbackID: String,
         title: String = "", artists: [String] = [], album: String = "", duration: TimeInterval = 0) {
        self.source = source
        self.lyricID = lyricID
        self.playbackID = playbackID
        self.title = title
        self.artists = artists
        self.album = album
        self.duration = duration
    }

    init(_ request: CatalogLyricsRequest) {
        source = request.source
        lyricID = request.lyricID
        playbackID = request.playbackID
        title = request.title
        artists = request.artists
        album = request.album
        duration = request.duration
    }

    var preferredID: String? {
        let trimmedLyricID = lyricID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedLyricID, !trimmedLyricID.isEmpty {
            return trimmedLyricID
        }
        let trimmedPlaybackID = playbackID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedPlaybackID.isEmpty ? nil : trimmedPlaybackID
    }
}

/// Playback fallback channels, independent from catalog/account sources.
nonisolated enum UnblockChannel: String, CaseIterable, Identifiable, Sendable {
    case pyncmd
    case youtube

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pyncmd: "pyncmd"
        case .youtube: "YouTube Music（实验）"
        }
    }
}

/// Resolves a provider-owned track when its official stream is unavailable.
/// Channel selection and health gating belong to UnlockChannelStore.
nonisolated enum UnblockService {
    private static let logger = Logger(
        subsystem: "app.eonsen.elk",
        category: "qq-unlock"
    )

    struct Resolved: Sendable {
        let url: URL
        let channel: UnblockChannel
        let bitrate: Int
        let size: Int64
    }

    struct ResolvedLyrics: Equatable, Sendable {
        let original: String
        let translated: String?
        let channel: UnblockChannel
    }

    enum ResolutionError: LocalizedError, Sendable {
        case noMatchingRecording
        case sourceFailed(PyncmdSource, String)
        case serviceUnavailable(PyncmdSource, String)

        var errorDescription: String? {
            switch self {
            case .noMatchingRecording:
                "备用音源未找到匹配的歌曲版本"
            case .sourceFailed(let source, let reason), .serviceUnavailable(let source, let reason):
                "\(source == .joox ? "Joox" : "网易云音乐") 备用音源：\(reason)"
            }
        }
    }

    static func resolve(
        _ query: UnblockQuery,
        bitrate: Int = 999,
        channel: UnblockChannel = .pyncmd,
        client: PyncmdClient = .shared,
        youtubeClient: YouTubeUnlockProvider = .shared,
        onYouTubeProgress: @escaping @Sendable (YouTubeUnlockStage) async -> Void = { _ in }
    ) async throws -> Resolved {
        try Task.checkCancellation()
        if channel == .youtube {
            let recording = YouTubeRecording(title: query.title, artists: query.artists,
                                             album: query.album, duration: query.duration)
            let audio = try await youtubeClient.resolve(recording, onProgress: onYouTubeProgress)
            try Task.checkCancellation()
            return Resolved(url: audio.url, channel: .youtube, bitrate: audio.bitrate, size: audio.size)
        }
        if let source = PyncmdSource(catalogSource: query.source) {
            return try await resolveDirect(
                source: source,
                id: query.playbackID,
                bitrate: bitrate,
                client: client
            )
        }
        guard query.source == .qq else { throw PyncmdError.invalidSource }
        return try await resolveQQByMetadata(query, bitrate: bitrate, client: client)
    }

    private static func resolveDirect(
        source: PyncmdSource,
        id: String,
        bitrate: Int,
        client: PyncmdClient
    ) async throws -> Resolved {
        do {
            let audio = try await client.stream(
                source: source,
                id: id,
                bitrate: bitrate
            )
            return Resolved(
                url: audio.url,
                channel: .pyncmd,
                bitrate: audio.bitrate,
                size: audio.size
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let code = (error as? PyncmdError)?.diagnosticCode ?? "unexpected_error"
            logger.debug(
                "Unlock stream failed source=\(source.rawValue, privacy: .public) bitrate=\(bitrate, privacy: .public) error=\(code, privacy: .public)"
            )
            throw resolutionError(error, source: source)
        }
    }

    /// GD Studio no longer accepts the former `tencent` source. When QQ
    /// cannot provide official playback, resolve the same recording in
    /// a supported catalog without sending QQ identifiers or account cookies.
    private static func resolveQQByMetadata(
        _ query: UnblockQuery,
        bitrate: Int,
        client: PyncmdClient
    ) async throws -> Resolved {
        let title = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artists = query.artists
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "未知艺人" }
        guard !title.isEmpty, !artists.isEmpty else {
            throw ResolutionError.noMatchingRecording
        }

        let searchText = ([title] + Array(artists.prefix(2))).joined(separator: " ")
        let items: [PyncmdSearchItem]
        do {
            items = try await client.search(
                searchText,
                source: .joox,
                limit: 10
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let code = (error as? PyncmdError)?.diagnosticCode ?? "unexpected_error"
            logger.debug(
                "QQ unlock search failed error=\(code, privacy: .public)"
            )
            throw resolutionError(error, source: .joox)
        }
        try Task.checkCancellation()
        let matches = items.filter {
            isSameRecording($0, title: title, artists: artists,
                            album: query.album, duration: query.duration)
        }
        logger.debug("QQ unlock search candidates=\(items.count, privacy: .public) matched=\(matches.count, privacy: .public)")
        var lastError: Error = ResolutionError.noMatchingRecording
        var attemptedIDs = Set<String>()
        for item in matches where attemptedIDs.insert(item.id).inserted {
            try Task.checkCancellation()
            do {
                return try await resolveDirect(source: .joox, id: item.id,
                                               bitrate: bitrate, client: client)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if case ResolutionError.serviceUnavailable = error { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    private static func resolutionError(_ error: Error, source: PyncmdSource) -> ResolutionError {
        if let error = error as? PyncmdError, error.affectsServiceAvailability {
            return .serviceUnavailable(source, error.localizedDescription)
        }
        return .sourceFailed(source, error.localizedDescription)
    }

    static func isSameRecording(
        _ item: PyncmdSearchItem,
        title: String,
        artists: [String],
        album: String,
        duration: TimeInterval
    ) -> Bool {
        guard normalizedMatchText(item.name) == normalizedMatchText(title) else {
            return false
        }
        let expectedArtists = artists.map(normalizedMatchText).filter { !$0.isEmpty }
        let candidateArtists = item.artists.map(normalizedMatchText).filter { !$0.isEmpty }
        guard expectedArtists.contains(where: candidateArtists.contains) else {
            return false
        }

        let expectedAlbum = normalizedMatchText(album)
        let candidateAlbum = normalizedMatchText(item.album)
        var hasVersionEvidence = false
        if !expectedAlbum.isEmpty, !candidateAlbum.isEmpty {
            guard candidateAlbum == expectedAlbum else { return false }
            hasVersionEvidence = true
        }
        if duration > 0, item.duration > 0, abs(item.duration - duration) > 5 {
            return false
        } else if duration > 0, item.duration > 0 {
            hasVersionEvidence = true
        }
        return hasVersionEvidence
    }

    private static func normalizedMatchText(_ value: String) -> String {
        let simplified = value.applyingTransform(
            StringTransform("Traditional-Simplified"),
            reverse: false
        ) ?? value
        let folded = simplified.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        return String(folded.unicodeScalars.filter(CharacterSet.alphanumerics.contains))
            .lowercased()
    }

    static func resolve(_ track: Track, bitrate: Int = 999) async throws -> Resolved {
        try await resolve(UnblockQuery(track), bitrate: bitrate)
    }

    static func resolveLyrics(
        _ query: UnblockLyricsQuery,
        client: PyncmdClient = .shared
    ) async throws -> ResolvedLyrics? {
        try Task.checkCancellation()
        if let source = PyncmdSource(catalogSource: query.source), let id = query.preferredID {
            return try await loadLyrics(source: source, id: id, client: client)
        }
        guard query.source == .appleMusic else { return nil }

        // Apple identifiers belong only to MusicKit. Search supported catalogs
        // for the same recording and use their own lyric IDs without resolving audio.
        let title = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artists = query.artists.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "未知艺人" }
        guard !title.isEmpty, !artists.isEmpty else { return nil }
        let searchText = ([title] + Array(artists.prefix(2))).joined(separator: " ")
        var lastError: Error?
        for source in [PyncmdSource.joox, .netease] {
            try Task.checkCancellation()
            do {
                let items = try await client.search(searchText, source: source, limit: 10)
                try Task.checkCancellation()
                let matches = items.filter {
                    isSameRecording($0, title: title, artists: artists,
                                    album: query.album, duration: query.duration)
                }
                var attemptedIDs = Set<String>()
                for item in matches {
                    let id = item.lyricID?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let lyricID = id.flatMap { $0.isEmpty ? nil : $0 } ?? item.id
                    guard attemptedIDs.insert(lyricID).inserted else { continue }
                    try Task.checkCancellation()
                    do {
                        if let lyrics = try await loadLyrics(source: source, id: lyricID, client: client) {
                            return lyrics
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastError = error
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        if let lastError { throw lastError }
        return nil
    }

    private static func loadLyrics(
        source: PyncmdSource, id: String, client: PyncmdClient
    ) async throws -> ResolvedLyrics? {
        let lyrics = try await client.lyrics(source: source, id: id)
        try Task.checkCancellation()
        let original = lyrics.original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return nil }
        let trimmedTranslation = lyrics.translated?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let translated = trimmedTranslation.flatMap { $0.isEmpty ? nil : $0 }
        return ResolvedLyrics(
            original: original,
            translated: translated,
            channel: .pyncmd
        )
    }
}
