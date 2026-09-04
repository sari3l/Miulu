import Foundation

nonisolated struct NeteasePlaybackResponse: Decodable {
    let data: [NeteasePlaybackItem]
}

nonisolated struct NeteasePlaybackItem: Decodable {
    let id: Int64
    let url: String?
    let durationMilliseconds: Int64?
    let freeTrialInfo: NeteaseFreeTrialInfo?

    private enum CodingKeys: String, CodingKey {
        case id, url, freeTrialInfo
        case durationMilliseconds = "time"
    }
}

nonisolated struct NeteaseFreeTrialInfo: Decodable {}
