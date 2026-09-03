import Foundation

/// Pure policy boundary for QQ playback failures. Keeping classification and
/// routing here makes song-level fallback independently testable.
nonisolated enum QQPlaybackFallbackPolicy {
    static let routes: [PlaybackRoute] = [.official, .unlock]

    /// Errors that describe an unavailable recording, rather than a broken
    /// transport or an account/device policy that UnlockService cannot fix.
    /// Keep this list explicit: the fallback sends display metadata to a
    /// separate provider and must never become a catch-all retry.
    nonisolated enum FallbackReason: Equatable, Sendable {
        case loginRequired
        case loginExpired
        case streamUnavailable
        case playbackPermissionDenied
        case playbackCredentialUnavailable
    }

    static func error(forResponseCode code: Int) -> MusicServiceError {
        switch code {
        case 104003:
            .playbackPermissionDenied
        case 104004:
            .playbackCredentialUnavailable
        case 104013:
            .requestFailed("QQ 音乐限制了当前设备播放这首歌")
        default:
            .requestFailed("QQ 音乐返回了无法识别的播放状态（\(code)）")
        }
    }

    static func errorForUnavailableResponseCodes(_ codes: [Int]) -> MusicServiceError {
        let nonzeroCodes = Set(codes.filter { $0 != 0 })
        guard !nonzeroCodes.isEmpty else { return .streamUnavailable }
        if nonzeroCodes == [104003] {
            return .playbackPermissionDenied
        }
        if nonzeroCodes.isSubset(of: [104003, 104004]),
           nonzeroCodes.contains(104004) {
            return .playbackCredentialUnavailable
        }
        if nonzeroCodes.contains(104013) {
            return error(forResponseCode: 104013)
        }
        let codeList = nonzeroCodes.sorted().map(String.init).joined(separator: ", ")
        return .requestFailed("QQ 音乐返回了无法识别的播放状态（\(codeList)）")
    }

    static func fallbackReason(for error: Error) -> FallbackReason? {
        guard let serviceError = error as? MusicServiceError else { return nil }
        switch serviceError {
        case .loginRequired:
            return .loginRequired
        case .loginExpired:
            return .loginExpired
        case .streamUnavailable:
            return .streamUnavailable
        case .playbackPermissionDenied:
            return .playbackPermissionDenied
        case .playbackCredentialUnavailable:
            return .playbackCredentialUnavailable
        default:
            return nil
        }
    }

    static func shouldAdvanceToUnlock(
        source: CatalogSource,
        failedRoute: PlaybackRoute,
        error: Error
    ) -> Bool {
        guard source == .qq, failedRoute == .official else { return false }
        return fallbackReason(for: error) != nil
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
