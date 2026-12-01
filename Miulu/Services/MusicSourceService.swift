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
    let providerType: Int?
    let title: String
    let artistName: String
    let duration: TimeInterval

    init(_ track: Track) {
        source = track.source
        playbackID = track.playbackID
        providerType = track.providerType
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
    let title: String
    let artists: [String]
    let album: String
    let duration: TimeInterval

    init(source: CatalogSource, lyricID: String?, playbackID: String,
         title: String = "", artists: [String] = [], album: String = "", duration: TimeInterval = 0) {
        self.source = source
        self.lyricID = lyricID
        self.playbackID = playbackID
        self.title = title
        self.artists = artists
        self.album = album
        self.duration = duration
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
        title = track.name
        artists = track.artistNames
        album = track.albumName
        duration = track.duration
    }
}

nonisolated enum SourceLyricsProvenance: String, Codable, Equatable, Sendable {
    case official
    case pyncmd
}

nonisolated struct SourceLyrics: Codable, Equatable, Sendable {
    let original: String
    let translated: String?
    let provenance: SourceLyricsProvenance
}

nonisolated struct MusicPlaylistSnapshot: Identifiable, Equatable, Hashable, Sendable {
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
    /// Some providers support append only. Existing providers retain full editing.
    let allowsRemovingTracks: Bool

    var id: String { "\(source.rawValue):playlist:\(externalID)" }
    var entityID: CatalogEntityID {
        CatalogEntityID(source: source, kind: .playlist, providerID: externalID)
    }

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
        isEditable: Bool,
        allowsRemovingTracks: Bool = true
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
        self.allowsRemovingTracks = allowsRemovingTracks
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

nonisolated struct MusicHomeRecommendations: Equatable, Sendable {
    let playlists: [MusicPlaylistSnapshot]
    let tracks: [MusicTrackSnapshot]

    init(
        playlists: [MusicPlaylistSnapshot],
        tracks: [MusicTrackSnapshot]
    ) {
        self.playlists = playlists
        self.tracks = tracks
    }
}

/// A provider-owned radio or podcast channel. `externalID` is the identifier
/// accepted by that provider's station-detail endpoint.
nonisolated struct MusicRadioStationSnapshot: Identifiable, Equatable, Sendable {
    let source: CatalogSource
    let externalID: String
    let title: String
    let subtitle: String
    let artworkURL: String?
    let episodeCount: Int

    var id: String { "\(source.rawValue):radio:\(externalID)" }
}

/// A provider-ranked group of radio stations. The order of both sections and
/// their radios is preserved from the upstream radio catalogue.
nonisolated struct MusicRadioSectionSnapshot: Identifiable, Equatable, Sendable {
    let source: CatalogSource
    let externalID: String
    let title: String
    let radios: [MusicRadioStationSnapshot]

    var id: String { "\(source.rawValue):radio-section:\(externalID)" }
}

nonisolated enum MusicServiceError: LocalizedError, Sendable {
    case invalidResponse
    case loginRequired
    case loginExpired
    case sourceUnavailable
    case streamUnavailable
    case playbackPermissionDenied
    case playbackCredentialUnavailable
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
        case .playbackPermissionDenied:
            "当前 QQ 音乐账号没有这首歌的播放权限"
        case .playbackCredentialUnavailable:
            "QQ 音乐未能取得这首歌的播放凭据"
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

    /// Searches one provider page. Page numbering is one-based across all
    /// catalog services even when the upstream API uses an offset.
    func search(
        _ query: String,
        page: Int,
        limit: Int
    ) async throws -> [MusicTrackSnapshot]
}

nonisolated extension MusicCatalogSourceService {
    /// Compatibility entry point for existing callers.
    func search(_ query: String, limit: Int) async throws -> [MusicTrackSnapshot] {
        try await search(query, page: 1, limit: limit)
    }
}

/// A lightweight provider-owned suggestion returned while the user is still
/// composing a search. Selecting one commits its `query` to the full catalog
/// search; it is not itself a complete search result.
nonisolated struct MusicSearchSuggestion: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case keyword
        case track
        case artist
        case album
        case musicVideo
        case playlist
    }

    let source: CatalogSource
    let providerID: String
    let query: String
    let detail: String?
    let kind: Kind
    let artworkReference: String?
    let artworkSeed: String?

    var id: String {
        "\(source.rawValue):suggestion:\(kind.rawValue):\(providerID)"
    }

    static func limited(
        _ values: [MusicSearchSuggestion],
        to limit: Int
    ) -> [MusicSearchSuggestion] {
        var seen: Set<String> = []
        var result: [MusicSearchSuggestion] = []
        for value in values {
            let normalizedQuery = value.query
                .folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: Locale(identifier: "en_US_POSIX")
                )
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let key = value.kind == .keyword
                ? "keyword:\(normalizedQuery)"
                : "\(value.kind.rawValue):\(value.providerID)"
            guard !normalizedQuery.isEmpty, seen.insert(key).inserted else { continue }
            result.append(value)
            if result.count == max(limit, 1) { break }
        }
        return result
    }
}

/// Optional capability for sources that expose a low-cost autocomplete or
/// search-hint endpoint separate from their full catalog search.
nonisolated protocol MusicSearchSuggestionSourceService: MusicCatalogSourceService {
    func searchSuggestions(
        _ query: String,
        limit: Int
    ) async throws -> [MusicSearchSuggestion]
}

/// Provider-ranked category results for the unified search surface. Each
/// array preserves the ordering returned by its corresponding upstream
/// category endpoint.
nonisolated struct MusicCategorizedSearchResults: Sendable {
    let tracks: [MusicTrackSnapshot]
    /// `nil` means the category endpoint was unavailable and callers should
    /// fall back to entities derived from `tracks`; an empty array is a valid
    /// provider response.
    let artists: [MusicArtistSnapshot]?
    let albums: [MusicAlbumSnapshot]?
    let trackHasMore: Bool?
    let artistHasMore: Bool?
    let albumHasMore: Bool?

    init(
        tracks: [MusicTrackSnapshot],
        artists: [MusicArtistSnapshot]?,
        albums: [MusicAlbumSnapshot]?,
        trackHasMore: Bool? = nil,
        artistHasMore: Bool? = nil,
        albumHasMore: Bool? = nil
    ) {
        self.tracks = tracks
        self.artists = artists
        self.albums = albums
        self.trackHasMore = trackHasMore
        self.artistHasMore = artistHasMore
        self.albumHasMore = albumHasMore
    }
}

/// Optional capability for providers that expose independent song, artist,
/// and album searches instead of requiring those entities to be inferred
/// from song rows.
nonisolated protocol MusicCategorizedSearchSourceService: MusicCatalogSourceService {
    func categorizedSearch(
        _ query: String,
        page: Int,
        limit: Int
    ) async throws -> MusicCategorizedSearchResults
}

/// One provider page plus the upstream pagination metadata needed to request
/// the next page without guessing from the number of mapped rows.
nonisolated struct MusicCatalogPage<Item: Sendable>: Sendable {
    let items: [Item]
    let page: Int
    let pageSize: Int
    let totalCount: Int?
    let hasMore: Bool

    init(
        items: [Item],
        page: Int,
        pageSize: Int,
        totalCount: Int?,
        hasMore: Bool
    ) {
        self.items = items
        self.page = page
        self.pageSize = pageSize
        self.totalCount = totalCount
        self.hasMore = hasMore
    }
}

extension MusicCatalogPage: Codable where Item: Codable {}

nonisolated struct MusicArtistContent: Codable, Sendable {
    let tracks: MusicCatalogPage<MusicTrackSnapshot>
    let albums: MusicCatalogPage<MusicAlbumSnapshot>
}

/// Optional catalog-detail capability. Sources that only support search do
/// not need to manufacture empty album or artist responses.
nonisolated protocol MusicCatalogDetailService: MusicCatalogSourceService {
    func albumTracks(
        id: String,
        page: Int,
        limit: Int
    ) async throws -> MusicCatalogPage<MusicTrackSnapshot>

    func artistContent(
        id: String,
        page: Int,
        limit: Int
    ) async throws -> MusicArtistContent

    func artistTracks(id: String, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot>
}

extension MusicCatalogDetailService {
    func artistTracks(id: String, page: Int, limit: Int) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        try await artistContent(id: id, page: page, limit: limit).tracks
    }
}

/// Official playback capability. Joox deliberately does not conform: its
/// playback is resolved only through UnlockService.
nonisolated protocol MusicOfficialPlaybackService: Sendable {
    var source: CatalogSource { get }

    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL
}

/// Native SDK playback identifies an item instead of exposing an audio URL.
nonisolated protocol MusicNativePlaybackService: Sendable {
    var source: CatalogSource { get }
    func nativePlaybackID(for request: CatalogPlaybackRequest) async throws -> String
    func previewURL(for request: CatalogPlaybackRequest) async throws -> URL
}

extension MusicNativePlaybackService {
    nonisolated func previewURL(for request: CatalogPlaybackRequest) async throws -> URL {
        throw MusicServiceError.streamUnavailable
    }
}

/// Official lyric capability. CatalogService owns the fallback policy so
/// providers only need to return their source's raw lyric response.
nonisolated protocol MusicOfficialLyricsService: Sendable {
    var source: CatalogSource { get }

    func lyrics(for request: CatalogLyricsRequest) async throws -> SourceLyrics
}

/// Account capability. Keeping this separate prevents catalog-only sources
/// from entering QR login, Keychain restoration, or logout flows.
nonisolated enum MusicAccountLogoutScope: Sendable {
    case thisDevice, allDevices
}

nonisolated protocol MusicAccountService: Sendable {
    var source: CatalogSource { get }
    var supportedLoginMethods: [MusicLoginMethod] { get }

    func restoreAccount() async -> MusicSourceAccount?
    func beginQRCodeLogin(method: MusicLoginMethod) async throws -> MusicLoginTicket
    func pollQRCodeLogin(_ ticket: MusicLoginTicket) async throws -> MusicLoginState
    func logout() async
    func logout(scope: MusicAccountLogoutScope) async throws
    func reloadStoredSession() async throws -> Bool
}

nonisolated extension MusicAccountService {
    func logout(scope: MusicAccountLogoutScope) async throws { await logout() }
    func reloadStoredSession() async throws -> Bool { false }
}

/// Device-managed accounts participate in the library roster without QR login,
/// Keychain credentials, or an application-owned logout operation.
nonisolated protocol MusicSystemAccountService: Sendable {
    var source: CatalogSource { get }
    func restoreSystemAccount() async throws -> MusicSourceAccount?
}

nonisolated protocol MusicAccountPlaylistService: Sendable {
    var source: CatalogSource { get }

    func playlists(for account: MusicSourceAccount) async throws -> [MusicPlaylistSnapshot]
    func playlistTracks(id: String) async throws -> [MusicTrackSnapshot]
    func playlistTracks(id: String, ownerAccountID: String) async throws -> [MusicTrackSnapshot]
    func addTrack(id: String, to playlistID: String) async throws
    func removeTrack(id: String, from playlistID: String) async throws
    func addTrack(id: String, providerType: Int?, to playlistID: String) async throws
    func removeTrack(id: String, providerType: Int?, from playlistID: String) async throws
}

nonisolated extension MusicAccountPlaylistService {
    func playlistTracks(id: String, ownerAccountID: String) async throws -> [MusicTrackSnapshot] {
        try await playlistTracks(id: id)
    }
    func addTrack(id: String, providerType: Int?, to playlistID: String) async throws {
        try await addTrack(id: id, to: playlistID)
    }

    func removeTrack(id: String, providerType: Int?, from playlistID: String) async throws {
        try await removeTrack(id: id, from: playlistID)
    }
}

/// A write belongs to one authenticated generation, not merely a provider
/// actor. This value contains no credentials and must also bind compensation.
nonisolated struct MusicPlaylistMutationContext: Equatable, Sendable {
    let source: CatalogSource
    let ownerAccountID: String
    let sessionID: String
}

/// Optional write capability. Readers may still implement the original playlist
/// service; the library rejects editing unless this binding is available.
nonisolated protocol MusicAccountPlaylistMutationService: MusicAccountPlaylistService {
    func playlistMutationContext(ownerAccountID: String) async throws -> MusicPlaylistMutationContext
    func validatePlaylistMutationContext(_ context: MusicPlaylistMutationContext) async throws
    func addTrack(id: String, providerType: Int?, to playlistID: String,
                  context: MusicPlaylistMutationContext) async throws
    func removeTrack(id: String, providerType: Int?, from playlistID: String,
                     context: MusicPlaylistMutationContext) async throws
}

/// Optional account-scoped recommendations. This capability is intentionally
/// separate from `MusicSourceService` because not every account provider has a
/// stable recommendation endpoint.
nonisolated protocol MusicHomeRecommendationService: Sendable {
    var source: CatalogSource { get }

    func homeRecommendations(
        for account: MusicSourceAccount
    ) async throws -> MusicHomeRecommendations
}

/// Public editorial releases, independent of account-scoped recommendations.
nonisolated protocol MusicDiscoverySourceService: Sendable {
    func newReleaseTracks() async throws -> [MusicTrackSnapshot]
}

/// Optional public album catalogue; advertised only by providers with this feed.
nonisolated protocol MusicAlbumDiscoverySourceService: Sendable {
    func newReleaseAlbums() async throws -> [MusicAlbumSnapshot]
}

/// Optional radio/podcast capability. Accounts are optional because both
/// providers expose public stations while still accepting credentials for
/// stations whose availability is account-dependent.
nonisolated protocol MusicRadioService: Sendable {
    var source: CatalogSource { get }

    func radioSections(
        for account: MusicSourceAccount?
    ) async throws -> [MusicRadioSectionSnapshot]

    func radioTracks(
        for station: MusicRadioStationSnapshot,
        account: MusicSourceAccount?
    ) async throws -> [MusicTrackSnapshot]
}

/// Full source service used by NetEase and QQ Music.
nonisolated protocol MusicSourceService:
    MusicCatalogSourceService,
    MusicOfficialPlaybackService,
    MusicOfficialLyricsService,
    MusicAccountService,
    MusicAccountPlaylistService
{}

/// Registry membership determines availability; persisted source IDs outlive adapters.
nonisolated struct MusicSourceRegistry: Sendable {
    private let services: [CatalogSource: any MusicCatalogSourceService]
    private let enabledSources: Set<CatalogSource>
    private let isSourceEnabled: @Sendable (CatalogSource) -> Bool

    init(services: [CatalogSource: any MusicCatalogSourceService], enabledSources: Set<CatalogSource>? = nil,
         isSourceEnabled: @escaping @Sendable (CatalogSource) -> Bool = { _ in true }) {
        self.services = services
        self.enabledSources = enabledSources ?? Set(services.keys)
        self.isSourceEnabled = isSourceEnabled
    }

    init(netease: any MusicSourceService, qq: any MusicSourceService, joox: any MusicCatalogSourceService) {
        self.init(services: [.netease: netease, .qq: qq, .joox: joox])
    }

    var registeredSources: [CatalogSource] {
        CatalogSourcePriority.ordered(services.keys.filter(enabledSources.contains).sorted { $0.rawValue < $1.rawValue }, by: { $0 })
    }
    var catalogSources: [CatalogSource] { registeredSources.filter(isSourceEnabled) }
    var accountSources: [CatalogSource] { catalogSources.filter { accountService(for: $0) != nil } }
    var libraryAccountSources: [CatalogSource] {
        catalogSources.filter { accountService(for: $0) != nil || systemAccountService(for: $0) != nil }
    }
    func catalogService(for source: CatalogSource) -> (any MusicCatalogSourceService)? {
        enabledSources.contains(source) && isSourceEnabled(source) ? services[source] : nil
    }
    func catalogDetailService(for source: CatalogSource) -> (any MusicCatalogDetailService)? {
        catalogService(for: source) as? any MusicCatalogDetailService
    }
    func searchSuggestionService(for source: CatalogSource) -> (any MusicSearchSuggestionSourceService)? {
        catalogService(for: source) as? any MusicSearchSuggestionSourceService
    }
    func accountService(for source: CatalogSource) -> (any MusicAccountService)? {
        catalogService(for: source) as? any MusicAccountService
    }
    func systemAccountService(for source: CatalogSource) -> (any MusicSystemAccountService)? {
        catalogService(for: source) as? any MusicSystemAccountService
    }
    func accountPlaylistService(for source: CatalogSource) -> (any MusicAccountPlaylistService)? {
        catalogService(for: source) as? any MusicAccountPlaylistService
    }
    func homeRecommendationService(for source: CatalogSource) -> (any MusicHomeRecommendationService)? {
        catalogService(for: source) as? any MusicHomeRecommendationService
    }
    func discoveryService(for source: CatalogSource) -> (any MusicDiscoverySourceService)? {
        catalogService(for: source) as? any MusicDiscoverySourceService
    }
    func radioService(for source: CatalogSource) -> (any MusicRadioService)? {
        catalogService(for: source) as? any MusicRadioService
    }
    func officialPlaybackService(for source: CatalogSource) -> (any MusicOfficialPlaybackService)? {
        catalogService(for: source) as? any MusicOfficialPlaybackService
    }
    func nativePlaybackService(for source: CatalogSource) -> (any MusicNativePlaybackService)? {
        catalogService(for: source) as? any MusicNativePlaybackService
    }
    func supportsOfficialPlayback(for source: CatalogSource) -> Bool {
        officialPlaybackService(for: source) != nil || nativePlaybackService(for: source) != nil
    }
    func officialLyricsService(for source: CatalogSource) -> (any MusicOfficialLyricsService)? {
        catalogService(for: source) as? any MusicOfficialLyricsService
    }
}
