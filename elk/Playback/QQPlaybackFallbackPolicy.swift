import Foundation

/// QQ response classification and credential freshness. Cross-source retry
/// order belongs to PlaybackResolutionPlan, regardless of the failure category.
nonisolated enum QQPlaybackFallbackPolicy {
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
