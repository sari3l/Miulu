import Foundation

/// NetEase returns a 30-second playable preview for some tracks that are not
/// available in full. Treat that response as unavailable so playback can
/// continue through the existing unlock route.
nonisolated enum NeteasePlaybackAvailabilityPolicy {
    static let restrictedPreviewDurationMilliseconds: Int64 = 30_000
    static let restrictedPreviewToleranceMilliseconds: Int64 = 1_000
    static let minimumRestrictedPreviewShortfallSeconds: TimeInterval = 5

    static func isRestrictedPreview(
        durationMilliseconds: Int64?,
        expectedDurationSeconds: TimeInterval,
        hasFreeTrialInfo: Bool = false
    ) -> Bool {
        if hasFreeTrialInfo { return true }
        guard let durationMilliseconds,
              expectedDurationSeconds.isFinite,
              expectedDurationSeconds > 0
        else { return false }
        let lowerBound = restrictedPreviewDurationMilliseconds
            - restrictedPreviewToleranceMilliseconds
        let upperBound = restrictedPreviewDurationMilliseconds
            + restrictedPreviewToleranceMilliseconds
        guard (lowerBound...upperBound).contains(durationMilliseconds) else {
            return false
        }

        let reportedDurationSeconds = TimeInterval(durationMilliseconds) / 1_000
        return expectedDurationSeconds - reportedDurationSeconds
            > minimumRestrictedPreviewShortfallSeconds
    }
}
