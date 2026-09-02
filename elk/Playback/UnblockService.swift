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

    init(source: CatalogSource, lyricID: String?, playbackID: String) {
        self.source = source
        self.lyricID = lyricID
        self.playbackID = playbackID
    }

    init(_ request: CatalogLyricsRequest) {
        source = request.source
        lyricID = request.lyricID
        playbackID = request.playbackID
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

/// Internal providers used by UnlockService. A provider is not a CatalogSource
/// and is never exposed as a selectable search or playback source.
nonisolated enum UnblockChannel: String, Sendable {
    case pyncmd

    var displayName: String {
        switch self {
        case .pyncmd: "pyncmd"
        }
    }
}

/// Resolves a provider-owned track when its official stream is unavailable.
/// pyncmd is currently the only channel; more channels can be added here
/// without changing catalog/account source semantics.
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

    static func resolve(_ query: UnblockQuery, bitrate: Int = 999) async -> Resolved? {
        if let source = PyncmdSource(catalogSource: query.source) {
            return await resolveDirect(
                source: source,
                id: query.playbackID,
                bitrate: bitrate
            )
        }
        guard query.source == .qq else { return nil }
        return await resolveQQByMetadata(query, bitrate: bitrate)
    }

    private static func resolveDirect(
        source: PyncmdSource,
        id: String,
        bitrate: Int
    ) async -> Resolved? {
        do {
            let audio = try await PyncmdClient.shared.stream(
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
        } catch {
            logger.debug(
                "Unlock stream failed source=\(source.rawValue, privacy: .public) error=\(String(describing: type(of: error)), privacy: .public)"
            )
            return nil
        }
    }

    /// GD Studio no longer accepts the former `tencent` source. When QQ
    /// explicitly denies playback entitlement, resolve the same recording in
    /// a supported catalog without sending QQ identifiers or account cookies.
    private static func resolveQQByMetadata(
        _ query: UnblockQuery,
        bitrate: Int
    ) async -> Resolved? {
        let title = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artists = query.artists
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "未知艺人" }
        guard !title.isEmpty, !artists.isEmpty else { return nil }

        let searchText = ([title] + Array(artists.prefix(2))).joined(separator: " ")
        do {
            let items = try await PyncmdClient.shared.search(
                searchText,
                source: .joox,
                limit: 10
            )
            logger.debug("QQ unlock search candidates=\(items.count, privacy: .public)")
            try Task.checkCancellation()
            for item in items {
                let matches = isSameRecording(
                    item,
                    title: title,
                    artists: artists,
                    album: query.album,
                    duration: query.duration
                )
                logger.debug("QQ unlock candidate match=\(matches, privacy: .public)")
                guard matches else { continue }
                if let resolved = await resolveDirect(
                    source: .joox,
                    id: item.id,
                    bitrate: bitrate
                ) {
                    return resolved
                }
                try Task.checkCancellation()
            }
        } catch {
            logger.debug(
                "QQ unlock search failed error=\(String(describing: type(of: error)), privacy: .public)"
            )
            return nil
        }
        return nil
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

    static func resolve(_ track: Track, bitrate: Int = 999) async -> Resolved? {
        await resolve(UnblockQuery(track), bitrate: bitrate)
    }

    static func resolveLyrics(_ query: UnblockLyricsQuery) async throws -> ResolvedLyrics? {
        try Task.checkCancellation()
        guard let source = PyncmdSource(catalogSource: query.source),
              let id = query.preferredID
        else {
            return nil
        }

        let lyrics = try await PyncmdClient.shared.lyrics(source: source, id: id)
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
