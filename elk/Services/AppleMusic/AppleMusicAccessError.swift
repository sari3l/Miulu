import Foundation
import MusicKit

nonisolated enum AppleMusicAccessError: LocalizedError, Sendable {
    case authorizationRequired
    case subscriptionRequired
    case songUnavailable

    var errorDescription: String? {
        switch self {
        case .authorizationRequired: "请在音乐账号设置中授权 Apple Music"
        case .subscriptionRequired: "当前 Apple Music 订阅无法播放曲库内容"
        case .songUnavailable: "这首歌在当前 Apple Music 地区暂时不可播放"
        }
    }

    static func requireAuthorization() throws {
        guard MusicAuthorization.currentStatus == .authorized else { throw Self.authorizationRequired }
    }
}
