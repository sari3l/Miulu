import Foundation

/// Snapshot of a catalog track passed into the unlock pipeline.
nonisolated struct UnblockQuery: Sendable {
    let source: CatalogSource
    let playbackID: String

    init(_ track: Track) {
        source = track.source
        playbackID = track.externalID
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
}
