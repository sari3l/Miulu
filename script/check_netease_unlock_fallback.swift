import Foundation

@main
struct NeteaseUnlockFallbackProbe {
    static func main() throws {
        let restrictedResponse = try decodeResponse(
            #"{"data":[{"id":316429,"url":"https://music.126.net/preview.mp3","freeTrialInfo":{"start":0,"end":30},"time":30040}]}"#
        )
        let legitimateShortResponse = try decodeResponse(
            #"{"data":[{"id":26387324,"url":"https://music.126.net/full.mp3","freeTrialInfo":null,"time":30013}]}"#
        )
        guard let restrictedItem = restrictedResponse.data.first,
              let legitimateShortItem = legitimateShortResponse.data.first,
              restrictedItem.durationMilliseconds == 30_040,
              restrictedItem.freeTrialInfo != nil,
              legitimateShortItem.durationMilliseconds == 30_013,
              legitimateShortItem.freeTrialInfo == nil
        else {
            throw ProbeError.responseDecodingRegression
        }

        guard NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: 30_000,
            expectedDurationSeconds: 180
        ),
        NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: restrictedItem.durationMilliseconds,
            expectedDurationSeconds: 199.041,
            hasFreeTrialInfo: restrictedItem.freeTrialInfo != nil
        ),
        NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: 30_040,
            expectedDurationSeconds: 199.041
        ),
        !NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: 29_546,
            expectedDurationSeconds: 29.546
        ),
        !NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: legitimateShortItem.durationMilliseconds,
            expectedDurationSeconds: 30.013,
            hasFreeTrialInfo: legitimateShortItem.freeTrialInfo != nil
        ),
        !NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: 30_040,
            expectedDurationSeconds: 34.5
        ),
        !NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: 30_040,
            expectedDurationSeconds: 35.040
        ),
        NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: 30_040,
            expectedDurationSeconds: 35.041
        ),
        !NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: 30_040,
            expectedDurationSeconds: 0
        ),
        !NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: 180_000,
            expectedDurationSeconds: 199.041
        ),
        NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: 180_000,
            expectedDurationSeconds: 180,
            hasFreeTrialInfo: true
        ),
        !NeteasePlaybackAvailabilityPolicy.isRestrictedPreview(
            durationMilliseconds: nil,
            expectedDurationSeconds: 180
        ) else {
            throw ProbeError.policyRegression
        }

        print("NetEase 30-second unlock fallback probe: ok")
    }

    private static func decodeResponse(_ json: String) throws -> NeteasePlaybackResponse {
        guard let data = json.data(using: .utf8) else {
            throw ProbeError.responseDecodingRegression
        }
        return try JSONDecoder().decode(NeteasePlaybackResponse.self, from: data)
    }

    private enum ProbeError: Error {
        case policyRegression
        case responseDecodingRegression
    }
}
