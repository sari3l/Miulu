import SwiftUI
import SwiftData
import Observation

struct HomeHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("主页")
                .font(.system(size: 34, weight: .bold))
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
    }
}

struct HomeFeaturedSection: View {
    let items: [HomeFeaturedRecommendation]
    let loggedInSources: [CatalogSource]
    let recommendationStates: [CatalogSource: HomeSourceRecommendationState]
    let retryRecommendations: (CatalogSource) -> Void
    let playPlaylist: (LibraryPlaylistValue) -> Void
    let playTrack: (Track) -> Void
    let playAlbum: (Album) -> Void
    let playRemotePlaylist: (MusicPlaylistSnapshot, PlaybackIntent) async throws -> Void
    let playTrackQueue: (CatalogSource, [Track]) -> Void
    var title = "专属精选推荐"
    var subtitle = "基于你的音乐账号、资料库与最近播放"

    var body: some View {
        if !items.isEmpty || !loggedInSources.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title2.weight(.bold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)

                ForEach(loggedInSources, id: \.self) { source in
                    HomeFeaturedRecommendationStatus(
                        source: source,
                        state: recommendationStates[source] ?? HomeSourceRecommendationState(),
                        retry: { retryRecommendations(source) }
                    )
                }

                if !items.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 18) {
                            ForEach(items) { item in
                                HomeFeaturedItemLink(
                                    item: item,
                                    playPlaylist: playPlaylist,
                                    playTrack: playTrack,
                                    playAlbum: playAlbum,
                                    playRemotePlaylist: playRemotePlaylist,
                                    playTrackQueue: playTrackQueue
                                )
                                    .containerRelativeFrame(
                                        .horizontal,
                                        count: visibleCardCount,
                                        span: 1,
                                        spacing: 18
                                    )
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                    }
                }
            }
        }
    }

    private var visibleCardCount: Int {
#if os(macOS)
        4
#else
        2
#endif
    }
}

private struct HomeRecentlyPlayedSection: View {
    let items: [HomeRecentlyPlayedItem]
    let playlistID: UUID?
    let playItem: (HomeRecentlyPlayedItem) -> Void

    var body: some View {
        Shelf(
            title: "最近播放",
            items: items,
            showsTitleChevron: playlistID != nil,
            titleRoute: playlistID.map(Route.playlist)
        ) { item in
            HomeRecentlyPlayedCard(
                item: item,
                play: { playItem(item) }
            )
        }
    }
}

private struct HomeRecentlyPlayedCard: View {
    let item: HomeRecentlyPlayedItem
    let play: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        PlayableMediaCard<Route>(
            title: item.title,
            subtitle: item.subtitle,
            seed: item.artworkSeed,
            url: item.artworkURL,
            navigationValue: item.navigationRoute,
            playbackState: playbackState,
            playbackAction: playbackAction,
            opensPlayerOnArtworkTap: !item.isAlbum
        )
    }

    private var playbackState: MediaCardPlaybackState {
        guard item.isCurrent(in: player) else { return .idle }
        if player.isResolving { return .loading }
        return player.isPlaying ? .playing : .paused
    }

    private func playbackAction() {
        guard item.isCurrent(in: player) else {
            play()
            return
        }
        if !player.isPlaying, player.progress >= 0.999 {
            player.restartCurrentTrack()
        } else {
            player.toggle()
        }
    }
}

struct HomeRecentlyPlayedContainer: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] {
        libraryRead.playlists.filter { $0.ownership == .local && $0.source == .mock && $0.kind == .recentlyPlayed }.sorted { $0.createdAt < $1.createdAt }
    }
    @State private var presentation = HomeRecentlyPlayedPresentation()

    var body: some View {
        // A lazy stack drops an empty Shelf before its task can appear.
        // Keep a layout anchor while the first cached snapshot is prepared.
        ZStack(alignment: .topLeading) {
            Color.clear.frame(height: 0)
            HomeRecentlyPlayedSection(
                items: presentation.items,
                playlistID: recentPlaylist?.localID,
                playItem: play
            )
        }
        .task(id: presentation.key(playlistID: recentPlaylist?.localID, snapshot: libraryRead)) {
            await presentation.load(playlistID: recentPlaylist?.localID, snapshot: libraryRead)
        }
    }

    private var recentPlaylist: LibraryPlaylistValue? {
        playlists.first
    }

    private func play(_ item: HomeRecentlyPlayedItem) {
        let queue = item.tracks
        guard let track = queue.first else { return }
        player.play(
            track,
            in: queue,
            context: modelContext,
            originPlaylist: queue.count > 1 ? recentPlaylist : nil,
            originAlbum: item.album,
            originCatalogAlbumID: item.catalogAlbumID,
            originTitle: item.isAlbum ? item.title : nil
        )
    }
}

/// Opening the player invalidates its underlying view tree. Retain the recent
/// shelf's projections so that transition never rebuilds the entire history.
@MainActor @Observable
private final class HomeRecentlyPlayedPresentation {
    struct Key: Equatable {
        let playlistID: UUID?
        let sourceRevision: UUID
    }
    private(set) var items: [HomeRecentlyPlayedItem] = []
    @ObservationIgnored private var loadedKey: Key?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private(set) var buildCount = 0

    func key(playlistID: UUID?, snapshot: LibraryReadSnapshot) -> Key {
        Key(playlistID: playlistID, sourceRevision: snapshot.revision)
    }

    func load(playlistID: UUID?, snapshot: LibraryReadSnapshot) async {
        let nextKey = key(playlistID: playlistID, snapshot: snapshot)
        guard !Task.isCancelled else { return }
        let token = UUID(); generation = token
        guard nextKey != loadedKey else { return }
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let id = playlistID.flatMap { snapshot.resolve(.playlist, id: $0) }
            return snapshot.entries.filter { $0.playlistID == id && id != nil }.sorted {
                let lhs = $0.lastPlayedAt ?? $0.addedAt, rhs = $1.lastPlayedAt ?? $1.addedAt
                return lhs == rhs ? $0.position < $1.position : lhs > rhs
            }
        }
        do {
            let ordered = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            var builders: [HomeRecentlyPlayedItemBuilder] = []
            var indices: [HomeRecentlyPlayedIdentity: Int] = [:]
            var budget = LibraryBrowseBudget()
            for entry in ordered {
                guard !Task.isCancelled, generation == token else { return }
                if let track = entry.resolvedTrack(in: snapshot) {
                    let identity = HomeRecentlyPlayedIdentity(track: track)
                    if let index = indices[identity] { builders[index].append(track) }
                    else if builders.count < 12 {
                        indices[identity] = builders.count
                        builders.append(HomeRecentlyPlayedItemBuilder(identity: identity, track: track))
                    }
                }
                try await budget.checkpoint()
            }
            guard !Task.isCancelled, generation == token else { return }
            items = builders.map(HomeRecentlyPlayedItem.init)
            loadedKey = nextKey; buildCount += 1
        } catch { }
    }
}

private struct HomeRecentlyPlayedItem: Identifiable {
    let id: HomeRecentlyPlayedIdentity
    let representativeTrack: Track
    let tracks: [Track]
    let album: Album?
    let catalogAlbumID: CatalogEntityID?
    let title: String
    let subtitle: String
    let artworkSeed: String
    let artworkURL: String?

    var isAlbum: Bool { id.isAlbum }

    var navigationRoute: Route? {
#if os(iOS)
        guard isAlbum else { return nil }
        let snapshot = representativeTrack.pendingCatalogSnapshotData
            .flatMap { try? JSONDecoder().decode(MusicTrackSnapshot.self, from: $0) }
            ?? UnifiedRecordingStore.snapshot(representativeTrack)
        switch HomeRecentlyPlayedAlbumDestination.resolve(
            album: album, snapshot: snapshot, catalogAlbumID: catalogAlbumID,
            title: title, artworkURL: artworkURL
        ) {
        case .local(let id): return .album(id)
        case .catalog(let album): return .catalogAlbum(album)
        }
#else
        return nil
#endif
    }

    init(_ builder: HomeRecentlyPlayedItemBuilder) {
        let representativeTrack = builder.tracks[0]
        let album = builder.tracks.lazy.compactMap(\.album).first
        let albumTitle = builder.tracks.lazy
            .compactMap { track in
                HomeRecentlyPlayedIdentity.albumTitle(track)
            }
            .first

        id = builder.identity
        self.representativeTrack = representativeTrack
        tracks = builder.tracks
        self.album = album
        catalogAlbumID = builder.identity.albumProviderID.map {
            CatalogEntityID(
                source: representativeTrack.source,
                kind: .album,
                providerID: $0
            )
        }

        if let albumTitle, builder.identity.isAlbum {
            title = albumTitle
            subtitle = "专辑 · \(representativeTrack.artistName)"
            artworkSeed = album.map(albumArtworkSeed)
                ?? "\(representativeTrack.sourceRaw):album:\(builder.identity.seed)"
            artworkURL = Self.firstArtworkURL(
                [album?.pictureID] + builder.tracks.map(\.coverURL)
            )
        } else {
            title = representativeTrack.name
            subtitle = "\(representativeTrack.artistName)"
            artworkSeed = representativeTrack.sourceIdentity
            artworkURL = representativeTrack.coverURL
        }
    }

    func isCurrent(in player: PlayerController) -> Bool {
        guard let currentTrack = player.currentTrack,
              currentTrack.source == representativeTrack.source
        else {
            return false
        }

        switch id.kind {
        case .albumProvider, .albumLocal:
            if let album, player.queueOriginAlbumLocalID == album.localID {
                return true
            }
            if let catalogAlbumID,
               player.queueOriginCatalogAlbumID == catalogAlbumID {
                return true
            }
            return false
        case .albumName:
            return player.queueOriginTitle == title
                && HomeRecentlyPlayedIdentity(track: currentTrack) == id
        case .track:
            return !player.hasAlbumQueueOrigin
                && currentTrack.playbackID == representativeTrack.playbackID
        }
    }

    private static func firstArtworkURL(_ candidates: [String?]) -> String? {
        candidates.lazy.compactMap { candidate in
            guard let candidate else { return nil }
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }.first
    }
}

private struct HomeRecentlyPlayedItemBuilder {
    let identity: HomeRecentlyPlayedIdentity
    private(set) var tracks: [Track]

    init(identity: HomeRecentlyPlayedIdentity, track: Track) {
        self.identity = identity
        tracks = [track]
    }

    mutating func append(_ track: Track) {
        guard !tracks.contains(where: { $0.localID == track.localID }) else { return }
        tracks.append(track)
    }
}

private struct HomeRecentlyPlayedIdentity: Hashable {
    enum Kind: Hashable {
        case albumProvider(String)
        case albumLocal(UUID)
        case albumName(name: String, artist: String)
        case track(String)
    }

    let sourceRaw: String
    let kind: Kind

    init(track: Track) {
        sourceRaw = track.sourceRaw

        if let albumTitle = Self.albumTitle(track) {
            if let providerID = Self.normalizedIdentifier(track.album?.providerID)
                ?? Self.normalizedIdentifier(track.albumID) {
                kind = .albumProvider(providerID)
                return
            }
            if let album = track.album {
                kind = .albumLocal(album.localID)
                return
            }
            if let albumName = Self.normalizedAlbumName(albumTitle),
               let artistName = Self.normalizedArtistName(track.artistName) {
                kind = .albumName(name: albumName, artist: artistName)
                return
            }
        }

        let trackID = Self.normalizedIdentifier(track.providerID)
            ?? Self.normalizedIdentifier(track.playbackID)
            ?? track.localID.uuidString
        kind = .track(trackID)
    }

    var isAlbum: Bool {
        switch kind {
        case .albumProvider, .albumLocal, .albumName: true
        case .track: false
        }
    }

    var albumProviderID: String? {
        guard case .albumProvider(let providerID) = kind else { return nil }
        return providerID
    }

    var seed: String {
        switch kind {
        case .albumProvider(let value), .track(let value):
            value
        case .albumLocal(let value):
            value.uuidString
        case .albumName(let name, let artist):
            "\(name):\(artist)"
        }
    }

    static func albumTitle(_ track: Track) -> String? {
        let candidates = [track.album?.name, track.albumName]
        return candidates.lazy.compactMap { candidate in
            guard let candidate else { return nil }
            let collapsed = candidate
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
            guard normalizedAlbumName(collapsed) != nil else { return nil }
            return collapsed
        }.first
    }

    private static func normalizedIdentifier(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedAlbumName(_ value: String) -> String? {
        let normalized = normalizedText(value)

        guard !normalized.isEmpty,
              !["未知专辑", "unknown", "unknown album", "null"].contains(normalized)
        else {
            return nil
        }
        return normalized
    }

    private static func normalizedArtistName(_ value: String) -> String? {
        let normalized = normalizedText(value)

        guard !normalized.isEmpty,
              !["未知艺人", "unknown", "unknown artist", "null"].contains(normalized)
        else {
            return nil
        }
        return normalized
    }

    private static func normalizedText(_ value: String) -> String {
        value
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }
}

struct HomeMusicServiceSection: View {
    let section: HomeMusicServiceCollection
    let playTrack: (Track) -> Void
    let playAlbum: (Album) -> Void

    var body: some View {
        Shelf(title: section.title, items: section.items) { item in
            HomeDiscoveryMediaLink(
                item: item,
                playTrack: playTrack,
                playAlbum: playAlbum
            )
        }
    }
}

private struct HomeDiscoveryMediaLink: View {
    let item: HomeDiscoveryItem
    let playTrack: (Track) -> Void
    let playAlbum: (Album) -> Void

    var body: some View {
        Group {
            switch item.content {
            case .playlist(let playlist):
                LibraryPlayablePlaylistCard(playlist: playlist)
            case .album(let album):
                HomePlayableMediaCard(
                    item: item,
                    route: .album(album.localID),
                    play: { playAlbum(album) }
                )
            case .track(let track):
                HomePlayableMediaCard(
                    item: item,
                    route: nil,
                    play: { playTrack(track) }
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityLabel)
    }

}

struct HomeAlbumsSection: View {
    let albums: [Album]
    let playAlbum: (Album) -> Void

    var body: some View {
        if !albums.isEmpty {
            Shelf(
                title: "新专速递",
                items: albums,
                showsTitleChevron: true,
                titleRoute: .libraryAlbums
            ) { album in
                HomePlayableMediaCard(
                    item: HomeDiscoveryItem(album: album),
                    route: .album(album.localID),
                    play: { playAlbum(album) }
                )
            }
        }
    }
}

private struct HomeFeaturedRecommendationStatus: View {
    let source: CatalogSource
    let state: HomeSourceRecommendationState
    let retry: () -> Void

    var body: some View {
        switch state.phase {
        case .idle:
            EmptyView()
        case .loading:
            HomeRecommendationStatusRow(
                systemImage: nil,
                title: state.playlists.isEmpty && state.tracks.isEmpty
                    ? "正在加载\(recommendationName)…"
                    : "正在更新\(recommendationName)…",
                message: nil,
                showsProgress: true,
                retry: nil
            )
        case .loaded:
            EmptyView()
        case .empty:
            HomeRecommendationStatusRow(
                systemImage: "music.note.list",
                title: "暂无\(recommendationName)",
                message: emptyMessage,
                showsProgress: false,
                retry: retry
            )
        case .failed(let message):
            HomeRecommendationStatusRow(
                systemImage: "exclamationmark.triangle",
                title: "\(recommendationName)加载失败",
                message: message,
                showsProgress: false,
                retry: retry
            )
        }
    }

    private var playlistTitle: String {
        switch source {
        case .netease: "网易云推荐"
        case .qq: "QQ 音乐推荐"
        default: "\(source.displayName)推荐"
        }
    }

    private var recommendationName: String {
        playlistTitle
    }

    private var emptyMessage: String {
        switch source {
        case .netease: "网易云音乐暂时没有返回推荐内容。"
        default: "\(source.displayName)暂时没有返回推荐内容。"
        }
    }
}

private struct HomeRecommendationStatusRow: View {
    let systemImage: String?
    let title: String
    let message: String?
    let showsProgress: Bool
    let retry: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            if showsProgress {
                ProgressView()
                    .controlSize(.small)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if let message, !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 12)

            if let retry {
                Button("重试", action: retry)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
