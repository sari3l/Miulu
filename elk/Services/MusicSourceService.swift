import Foundation

nonisolated struct MusicSourceAccount: Identifiable, Codable, Equatable, Sendable {
    let source: CatalogSource
    let userID: String
    let nickname: String
    let avatarURL: String?

    var id: String { "\(source.rawValue):\(userID)" }
}

nonisolated enum MusicQRCodePayload: Equatable, Sendable {
    case text(String)
    case imageData(Data)
}

nonisolated enum MusicLoginMethod: String, Identifiable, Equatable, Sendable {
    case serviceApp
    case qq
    case wechat

    var id: String { rawValue }
}

nonisolated struct MusicLoginTicket: Identifiable, Equatable, Sendable {
    let source: CatalogSource
    let method: MusicLoginMethod
    let token: String
    let qrCode: MusicQRCodePayload

    var id: String { "\(source.rawValue):\(method.rawValue):\(token)" }
}

nonisolated enum MusicLoginState: Equatable, Sendable {
    case waiting
    case scanned(nickname: String?)
    case authenticated(MusicSourceAccount)
    case expired
}

nonisolated struct CatalogPlaybackRequest: Equatable, Sendable {
    let source: CatalogSource
    let playbackID: String
    let title: String
    let artistName: String
    let duration: TimeInterval

    init(_ track: Track) {
        source = track.source
        playbackID = track.externalID
        title = track.title
        artistName = track.artistName
        duration = track.duration
    }
}

nonisolated enum MusicServiceError: LocalizedError, Sendable {
    case invalidResponse
    case loginRequired
    case loginExpired
    case sourceUnavailable
    case streamUnavailable
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "音乐服务返回了无法识别的数据"
        case .loginRequired:
            "请先登录对应的音乐账号"
        case .loginExpired:
            "登录状态已失效，请重新扫码"
        case .sourceUnavailable:
            "该音乐来源暂时不可用"
        case .streamUnavailable:
            "该歌曲当前没有可用播放地址"
        case .requestFailed(let message):
            message
        }
    }
}

actor MusicSessionEventBus {
    static let shared = MusicSessionEventBus()

    private let stream: AsyncStream<CatalogSource>
    private let continuation: AsyncStream<CatalogSource>.Continuation

    private init() {
        let pair = AsyncStream<CatalogSource>.makeStream()
        stream = pair.stream
        continuation = pair.continuation
    }

    func events() -> AsyncStream<CatalogSource> {
        stream
    }

    func sessionExpired(for source: CatalogSource) {
        continuation.yield(source)
    }
}

/// Search/catalog capability shared by account-backed services and Joox.
nonisolated protocol MusicCatalogSourceService: Sendable {
    var source: CatalogSource { get }

    func search(_ query: String, limit: Int) async throws -> [CatalogSearchTrack]
}

/// Official playback capability. Joox deliberately does not conform: its
/// playback is resolved only through UnlockService.
nonisolated protocol MusicOfficialPlaybackService: Sendable {
    var source: CatalogSource { get }

    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL
}

/// Account capability. Keeping this separate prevents catalog-only sources
/// from entering QR login, Keychain restoration, or logout flows.
nonisolated protocol MusicAccountService: Sendable {
    var source: CatalogSource { get }
    var supportedLoginMethods: [MusicLoginMethod] { get }

    func restoreAccount() async -> MusicSourceAccount?
    func beginQRCodeLogin(method: MusicLoginMethod) async throws -> MusicLoginTicket
    func pollQRCodeLogin(_ ticket: MusicLoginTicket) async throws -> MusicLoginState
    func logout() async
}

/// Full source service used by NetEase and QQ Music.
nonisolated protocol MusicSourceService:
    MusicCatalogSourceService,
    MusicOfficialPlaybackService,
    MusicAccountService
{}

nonisolated struct MusicSourceRegistry: Sendable {
    let netease: any MusicSourceService
    let qq: any MusicSourceService
    let joox: any MusicCatalogSourceService

    init(
        netease: any MusicSourceService,
        qq: any MusicSourceService,
        joox: any MusicCatalogSourceService
    ) {
        self.netease = netease
        self.qq = qq
        self.joox = joox
    }

    let catalogSources: [CatalogSource] = [.netease, .qq, .joox]
    let accountSources: [CatalogSource] = [.netease, .qq]

    func catalogService(for source: CatalogSource) -> (any MusicCatalogSourceService)? {
        switch source {
        case .netease: netease
        case .qq: qq
        case .joox: joox
        case .mock, .spotify: nil
        }
    }

    func accountService(for source: CatalogSource) -> (any MusicAccountService)? {
        switch source {
        case .netease: netease
        case .qq: qq
        case .mock, .joox, .spotify: nil
        }
    }

    func officialPlaybackService(
        for source: CatalogSource
    ) -> (any MusicOfficialPlaybackService)? {
        switch source {
        case .netease: netease
        case .qq: qq
        case .mock, .joox, .spotify: nil
        }
    }
}
