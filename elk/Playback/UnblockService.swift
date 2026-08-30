import Foundation

/// Snapshot of a catalog track passed into the unlock pipeline.
nonisolated struct UnblockQuery: Sendable {
    let source: CatalogSource
    let playbackID: String

    init(_ track: Track) {
        source = track.source
        playbackID = track.playbackID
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
        guard let source = PyncmdSource(catalogSource: query.source) else { return nil }
        do {
            let audio = try await PyncmdClient.shared.stream(
                source: source,
                id: query.playbackID,
                bitrate: bitrate
            )
            return Resolved(
                url: audio.url,
                channel: .pyncmd,
                bitrate: audio.bitrate,
                size: audio.size
            )
        } catch {
            return nil
        }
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
