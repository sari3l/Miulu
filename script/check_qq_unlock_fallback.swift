import Foundation
import AVFoundation

nonisolated enum CatalogSource: String, Sendable {
    case mock
    case netease
    case qq
    case joox
    case spotify
    case appleMusic
}

nonisolated struct Track {
    let source: CatalogSource
    let playbackID: String
    let name: String
    let artistNames: [String]
    let albumName: String
    let duration: TimeInterval
}

nonisolated struct CatalogLyricsRequest {
    let source: CatalogSource
    let lyricID: String?
    let playbackID: String
    let title = ""
    let artists: [String] = []
    let album = ""
    let duration: TimeInterval = 0
}

nonisolated enum PlaybackRoute: Equatable, Sendable {
    case official
    case unlock
}

nonisolated enum MusicServiceError: LocalizedError, Sendable {
    case loginRequired
    case loginExpired
    case streamUnavailable
    case playbackPermissionDenied
    case playbackCredentialUnavailable
    case transientNetwork(String)
    case requestFailed(String)

    var errorDescription: String? { "probe" }
}

@main
struct QQUnlockFallbackProbe {
    static func main() async throws {
        let query = UnblockQuery(
            Track(
                source: .qq,
                playbackID: "must-not-be-used-by-third-party-fallback",
                name: "夜曲",
                artistNames: ["周杰伦"],
                albumName: "十一月的萧邦",
                duration: 226
            )
        )
        try verifyFallbackPolicy()
        try verifyRecordingMatch()
        if CommandLine.arguments.contains("--offline") {
            print("QQ classification and recording-match probe: ok")
            return
        }
        let result = try await UnblockService.resolve(query, bitrate: 999)
        guard result.url.scheme?.lowercased() == "https",
              result.bitrate > 0,
              result.size > 0
        else {
            throw ProbeError.unavailable
        }
        guard try await isPlayable(result.url, timeoutNanoseconds: 20_000_000_000) else {
            throw ProbeError.unplayable
        }
        print("QQ 104003 unlock probe: ok")
    }

    private static func verifyFallbackPolicy() throws {
        guard case .playbackPermissionDenied = QQPlaybackFallbackPolicy.error(forResponseCode: 104003),
              case .playbackCredentialUnavailable = QQPlaybackFallbackPolicy.errorForUnavailableResponseCodes([104003, 104004]),
              case .requestFailed = QQPlaybackFallbackPolicy.errorForUnavailableResponseCodes([104003, 104013]),
              case .requestFailed = QQPlaybackFallbackPolicy.errorForUnavailableResponseCodes([104003, 999999]),
              case .streamUnavailable = QQPlaybackFallbackPolicy.errorForUnavailableResponseCodes([0]) else {
            throw ProbeError.policyRegression
        }

        try QQPlaybackFallbackPolicy.validateCredentialRevision(
            hadCredential: true,
            expectedRevision: 7,
            currentRevision: 7
        )
        try QQPlaybackFallbackPolicy.validateCredentialRevision(
            hadCredential: true,
            expectedRevision: nil,
            currentRevision: 7
        )
        do {
            try QQPlaybackFallbackPolicy.validateCredentialRevision(
                hadCredential: true,
                expectedRevision: 6,
                currentRevision: 7
            )
            throw ProbeError.policyRegression
        } catch is CancellationError {
            // A stale authenticated response must be discarded before its
            // business code can reach the fallback classifier.
        }
    }

    private static func verifyRecordingMatch() throws {
        let expected = PyncmdSearchItem(
            id: "joox-id",
            name: "夜曲",
            artists: ["周杰倫"],
            album: "十一月的蕭邦",
            pictureID: nil,
            lyricID: nil,
            duration: 226
        )
        guard UnblockService.isSameRecording(
            expected,
            title: "夜曲",
            artists: ["周杰伦"],
            album: "十一月的萧邦",
            duration: 226
        ),
        !UnblockService.isSameRecording(
            replacing(expected, name: "夜曲 (Live)"),
            title: "夜曲",
            artists: ["周杰伦"],
            album: "十一月的萧邦",
            duration: 226
        ),
        !UnblockService.isSameRecording(
            replacing(expected, artists: ["周杰"]),
            title: "夜曲",
            artists: ["周杰伦"],
            album: "十一月的萧邦",
            duration: 226
        ),
        !UnblockService.isSameRecording(
            replacing(expected, artists: ["沐沐"]),
            title: "夜曲",
            artists: ["周杰伦"],
            album: "十一月的萧邦",
            duration: 226
        ),
        !UnblockService.isSameRecording(
            replacing(expected, album: "翻唱合集"),
            title: "夜曲",
            artists: ["周杰伦"],
            album: "十一月的萧邦",
            duration: 226
        ),
        !UnblockService.isSameRecording(
            replacing(expected, duration: 180),
            title: "夜曲",
            artists: ["周杰伦"],
            album: "十一月的萧邦",
            duration: 226
        ),
        !UnblockService.isSameRecording(
            replacing(expected, album: "", duration: 0),
            title: "夜曲",
            artists: ["周杰伦"],
            album: "",
            duration: 0
        ),
        !UnblockService.isSameRecording(
            replacing(expected, artists: ["王妃"]),
            title: "夜曲",
            artists: ["王菲"],
            album: "十一月的萧邦",
            duration: 226
        ),
        !UnblockService.isSameRecording(
            replacing(expected, name: "擎天"),
            title: "晴天",
            artists: ["周杰伦"],
            album: "十一月的萧邦",
            duration: 226
        ) else {
            throw ProbeError.matchRegression
        }
    }

    private static func isPlayable(
        _ url: URL,
        timeoutNanoseconds: UInt64
    ) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        return try await withThrowingTaskGroup(of: Bool.self) { group in
            defer {
                group.cancelAll()
                asset.cancelLoading()
            }
            group.addTask {
                try await asset.load(.isPlayable)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
                throw ProbeError.timedOut
            }
            guard let result = try await group.next() else {
                throw ProbeError.unplayable
            }
            return result
        }
    }

    private static func replacing(
        _ item: PyncmdSearchItem,
        name: String? = nil,
        artists: [String]? = nil,
        album: String? = nil,
        duration: TimeInterval? = nil
    ) -> PyncmdSearchItem {
        PyncmdSearchItem(
            id: item.id,
            name: name ?? item.name,
            artists: artists ?? item.artists,
            album: album ?? item.album,
            pictureID: item.pictureID,
            lyricID: item.lyricID,
            duration: duration ?? item.duration
        )
    }

    private enum ProbeError: Error {
        case unavailable
        case unplayable
        case policyRegression
        case matchRegression
        case timedOut
    }
}
