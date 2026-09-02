import Foundation

/// Pure policy boundary for QQ playback failures. Keeping classification and
/// routing here makes the narrow 104003 fallback independently testable.
nonisolated enum QQPlaybackFallbackPolicy {
    static let routes: [PlaybackRoute] = [.official, .unlock]

    static func error(forResponseCode code: Int) -> MusicServiceError {
        switch code {
        case 104003:
            .playbackPermissionDenied
        case 104004:
            .requestFailed("QQ 音乐未能获取这首歌的播放凭据，请稍后重试")
        case 104013:
            .requestFailed("QQ 音乐限制了当前设备播放这首歌")
        default:
            .streamUnavailable
        }
    }

    static func errorForUnavailableResponseCodes(_ codes: [Int]) -> MusicServiceError {
        let nonzeroCodes = Set(codes.filter { $0 != 0 })
        if nonzeroCodes == [104003] {
            return .playbackPermissionDenied
        }
        if nonzeroCodes.contains(104013) {
            return error(forResponseCode: 104013)
        }
        if nonzeroCodes.contains(104004) {
            return error(forResponseCode: 104004)
        }
        return .streamUnavailable
    }

    static func shouldAdvanceToUnlock(
        source: CatalogSource,
        failedRoute: PlaybackRoute,
        error: Error
    ) -> Bool {
        guard source == .qq, failedRoute == .official else { return false }
        guard let serviceError = error as? MusicServiceError else { return false }
        if case .playbackPermissionDenied = serviceError {
            return true
        }
        return false
    }

    static func runtimeFallbackRoutes(
        source: CatalogSource,
        resolvedRoute: PlaybackRoute,
        remainingRoutes: [PlaybackRoute]
    ) -> [PlaybackRoute] {
        source == .qq && resolvedRoute == .official ? [] : remainingRoutes
    }

    static func resolutionError(
        source: CatalogSource,
        failedRoute: PlaybackRoute,
        previousError: String?,
        currentError: String
    ) -> String {
        if source == .qq, failedRoute == .unlock {
            return "UnlockService 未找到可信的同版本音源"
        }
        return previousError ?? currentError
    }

    static func attachedTerminalError(
        source: CatalogSource,
        resolvedRoute: PlaybackRoute,
        resolutionError: String?
    ) -> String? {
        if source == .qq, resolvedRoute == .unlock {
            return nil
        }
        return resolutionError
    }

    static func validateCredentialRevision(
        hadCredential: Bool,
        expectedRevision: UInt64?,
        currentRevision: UInt64
    ) throws {
        guard hadCredential, let expectedRevision else { return }
        guard expectedRevision == currentRevision else {
            throw CancellationError()
        }
    }
}
