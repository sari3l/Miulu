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
        playbackID = track.playbackID
        title = track.name
        artistName = track.artistNames.isEmpty
            ? "未知艺人"
            : track.artistNames.joined(separator: " / ")
        duration = track.duration
    }
}

nonisolated struct CatalogLyricsRequest: Equatable, Sendable {
    let source: CatalogSource
    let lyricID: String?
    let playbackID: String

    init(source: CatalogSource, lyricID: String?, playbackID: String) {
        self.source = source
        self.lyricID = lyricID
        self.playbackID = playbackID
    }

    init(_ track: Track) {
        source = track.source
        let trimmedPlaybackID = track.playbackID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLyricID = track.lyricID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        lyricID = trimmedLyricID.flatMap { $0.isEmpty ? nil : $0 }
            ?? trimmedPlaybackID
        playbackID = trimmedPlaybackID
    }
}

nonisolated enum SourceLyricsProvenance: String, Equatable, Sendable {
    case official
    case pyncmd
}

nonisolated struct SourceLyrics: Equatable, Sendable {
    let original: String
    let translated: String?
    let provenance: SourceLyricsProvenance
}

nonisolated struct MusicPlaylistSnapshot: Identifiable, Equatable, Sendable {
    let source: CatalogSource
    let externalID: String
    /// Provider-specific identifier used for playlist mutations. QQ Music,
    /// for example, reads a playlist by `tid` but mutates it by `dirId`.
    let mutationID: String?
    let title: String
    let subtitle: String
    let artworkURL: String?
    let trackCount: Int
    let ownerAccountID: String
    let kind: PlaylistKind
    let isEditable: Bool

    var id: String { "\(source.rawValue):playlist:\(externalID)" }

    init(
        source: CatalogSource,
        externalID: String,
        mutationID: String? = nil,
        title: String,
        subtitle: String,
        artworkURL: String?,
        trackCount: Int,
        ownerAccountID: String,
        kind: PlaylistKind = .playlist,
        isEditable: Bool
    ) {
        self.source = source
        self.externalID = externalID
        self.mutationID = mutationID
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.trackCount = trackCount
        self.ownerAccountID = ownerAccountID
        self.kind = kind
        self.isEditable = isEditable
    }
}

nonisolated enum MusicServiceError: LocalizedError, Sendable {
    case invalidResponse
    case loginRequired
    case loginExpired
    case sourceUnavailable
    case streamUnavailable
    case lyricsUnavailable
    case transientNetwork(String)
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
        case .lyricsUnavailable:
            "该歌曲当前没有可用歌词"
        case .transientNetwork(let message):
            message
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

    func search(_ query: String, limit: Int) async throws -> [MusicTrackSnapshot]
}

/// Official playback capability. Joox deliberately does not conform: its
/// playback is resolved only through UnlockService.
nonisolated protocol MusicOfficialPlaybackService: Sendable {
    var source: CatalogSource { get }

    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL
}

/// Official lyric capability. CatalogService owns the fallback policy so
/// providers only need to return their source's raw lyric response.
nonisolated protocol MusicOfficialLyricsService: Sendable {
    var source: CatalogSource { get }

    func lyrics(for request: CatalogLyricsRequest) async throws -> SourceLyrics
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

nonisolated protocol MusicAccountPlaylistService: Sendable {
    var source: CatalogSource { get }

    func playlists(for account: MusicSourceAccount) async throws -> [MusicPlaylistSnapshot]
    func playlistTracks(id: String) async throws -> [MusicTrackSnapshot]
    func addTrack(id: String, to playlistID: String) async throws
    func removeTrack(id: String, from playlistID: String) async throws
}

/// Full source service used by NetEase and QQ Music.
nonisolated protocol MusicSourceService:
    MusicCatalogSourceService,
    MusicOfficialPlaybackService,
    MusicOfficialLyricsService,
    MusicAccountService,
    MusicAccountPlaylistService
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

    func accountPlaylistService(
        for source: CatalogSource
    ) -> (any MusicAccountPlaylistService)? {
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


    func officialLyricsService(
        for source: CatalogSource
    ) -> (any MusicOfficialLyricsService)? {
        switch source {
        case .netease: netease
        case .qq: qq
        case .mock, .joox, .spotify: nil
        }
    }
}
