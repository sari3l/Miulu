import Foundation
import AVFoundation

nonisolated enum CatalogSource: String, Sendable {
    case mock
    case netease
    case qq
    case joox
    case spotify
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
        guard let result = await UnblockService.resolve(query, bitrate: 999),
              result.url.scheme?.lowercased() == "https",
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
        let unlockResolutionError = QQPlaybackFallbackPolicy.resolutionError(
            source: .qq,
            failedRoute: .unlock,
            previousError: "permission",
            currentError: "route"
        )

        guard QQPlaybackFallbackPolicy.routes == [.official, .unlock],
        QQPlaybackFallbackPolicy.runtimeFallbackRoutes(
            source: .qq,
            resolvedRoute: .official,
            remainingRoutes: [.unlock]
        ).isEmpty,
        QQPlaybackFallbackPolicy.runtimeFallbackRoutes(
            source: .netease,
            resolvedRoute: .official,
            remainingRoutes: [.unlock]
        ) == [.unlock],
        case .playbackPermissionDenied = QQPlaybackFallbackPolicy.error(
            forResponseCode: 104003
        ),
        case .playbackPermissionDenied = QQPlaybackFallbackPolicy.errorForUnavailableResponseCodes(
            [104003, 104003]
        ),
        QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: MusicServiceError.playbackPermissionDenied
        ),
        QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: MusicServiceError.loginExpired
        ),
        QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: MusicServiceError.loginRequired
        ),
        QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: MusicServiceError.streamUnavailable
        ),
        QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: MusicServiceError.playbackCredentialUnavailable
        ),
        !QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: MusicServiceError.transientNetwork("offline")
        ),
        QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: QQPlaybackFallbackPolicy.error(forResponseCode: 104004)
        ),
        !QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: QQPlaybackFallbackPolicy.error(forResponseCode: 104013)
        ),
        !QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: QQPlaybackFallbackPolicy.error(forResponseCode: -1)
        ),
        QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: QQPlaybackFallbackPolicy.errorForUnavailableResponseCodes([104003, 104004])
        ),
        !QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: QQPlaybackFallbackPolicy.errorForUnavailableResponseCodes([104003, 104013])
        ),
        !QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: QQPlaybackFallbackPolicy.errorForUnavailableResponseCodes([104003, 999999])
        ),
        !QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .official,
            error: QQPlaybackFallbackPolicy.errorForUnavailableResponseCodes([104004, 999999])
        ),
        !QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .netease,
            failedRoute: .official,
            error: MusicServiceError.playbackPermissionDenied
        ),
        !QQPlaybackFallbackPolicy.shouldAdvanceToUnlock(
            source: .qq,
            failedRoute: .unlock,
            error: MusicServiceError.playbackPermissionDenied
        ),
        QQPlaybackFallbackPolicy.resolutionError(
            source: .qq,
            failedRoute: .official,
            previousError: nil,
            currentError: "permission"
        ) == "permission",
        unlockResolutionError == "未找到可信的同版本音源",
        !unlockResolutionError.contains("UnlockService"),
        QQPlaybackFallbackPolicy.attachedTerminalError(
            source: .qq,
            resolvedRoute: .unlock,
            resolutionError: "permission"
        ) == nil,
        QQPlaybackFallbackPolicy.attachedTerminalError(
            source: .netease,
            resolvedRoute: .unlock,
            resolutionError: "official"
        ) == "official" else {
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
