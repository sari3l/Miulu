import SwiftData
import SwiftUI

nonisolated enum BestSearchResult: Identifiable, Codable, Sendable {
    case artist(MusicArtistSnapshot)
    case track(MusicTrackSnapshot)
    case album(MusicAlbumSnapshot)

    var id: String {
        switch self {
        case .artist(let artist):
            "artist:\(String(describing: artist.id))"
        case .track(let track):
            "track:\(track.id)"
        case .album(let album):
            "album:\(String(describing: album.id))"
        }
    }

    func relevance(to query: String) -> SearchTextRelevance {
        switch self {
        case .artist(let artist):
            SearchTextRelevance.evaluate(
                query: query,
                primaryFields: [],
                secondaryFields: [artist.name]
            )
        case .track(let track):
            SearchTextRelevance.evaluate(
                query: query,
                primaryFields: [track.title],
                secondaryFields: track.artists + [track.album]
            )
        case .album(let album):
            SearchTextRelevance.evaluate(
                query: query,
                primaryFields: [album.title],
                secondaryFields: album.artistNames
            )
        }
    }
}

struct BestSearchResultCard: View {
    private enum FocusedControl: Hashable {
        case primary
        case playback
        case actions
    }

    let item: BestSearchResult
    let sourceTracks: [MusicTrackSnapshot]
    var size: SearchResultCardSize = .regular

    @Environment(\.catalogLibraryMetadata) private var libraryMetadata
    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(\.modelContext) private var modelContext
    @State private var isHovering = false
    @State private var artworkSourceID = UUID()
    @State private var isLoadingPlayback = false
    @State private var isShowingError = false
    @State private var errorMessage = ""
    @FocusState private var focusedControl: FocusedControl?

    var body: some View {
        Group {
            if case .track(let track) = item {
                card.musicTrackContextMenu(CatalogSearchImporter.transientTrack(from: track), play: playbackAction)
            } else {
                card.unhighlightedContextMenu { menuActions }
            }
        }
    }

    private var card: some View {
        ZStack(alignment: .bottomTrailing) {
            label
                .accessibilityHidden(true)

            mainControl
                .focused($focusedControl, equals: .primary)

            if supportsPlayback {
                artworkPlaybackButton
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .leading
                    )
                    .padding(.leading, size.padding)
            }

            actionsMenuButton
                .padding(8)
        }
        .frame(maxWidth: .infinity, minHeight: size.height, maxHeight: size.height)
        .contentShape(.rect(cornerRadius: 10))
        .onHover { isHovering = $0 }
        .buttonStyle(.plain)
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    @ViewBuilder
    private var mainControl: some View {
        switch item {
        case .artist(let artist):
            NavigationLink(value: Route.catalogArtist(artist)) {
                mainControlHitArea
            }
            .accessibilityLabel("查看艺人\(artist.name)")
            .accessibilityHint("打开艺人详情")
        case .track:
#if os(iOS)
            Button {
                if isCurrent {
                    player.presentNowPlaying(from: artworkSourceID)
                } else {
                    player.selectAndPresentNowPlaying(from: artworkSourceID, perform: playbackAction)
                }
            } label: { mainControlHitArea }
            .accessibilityLabel("打开\(title)的播放器")
            .accessibilityHint(isCurrent ? "打开完整播放器" : "播放歌曲并打开完整播放器")
#else
            Button(action: playbackAction) {
                mainControlHitArea
            }
            .accessibilityLabel(playbackAccessibilityLabel)
            .accessibilityValue(playbackAccessibilityValue)
            .accessibilityHint(isCurrent ? "切换播放状态" : "播放歌曲")
#endif
        case .album(let album):
            NavigationLink(value: albumRoute(album)) {
                mainControlHitArea
            }
            .accessibilityLabel("查看专辑\(album.title)")
            .accessibilityHint("打开专辑详情")
        }
    }

    private func albumRoute(_ album: MusicAlbumSnapshot) -> Route {
#if os(iOS)
        .artwork(.catalogAlbum(album), sourceID: artworkSourceID)
#else
        .catalogAlbum(album)
#endif
    }

    private var mainControlHitArea: some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: size.height, maxHeight: size.height)
            .contentShape(.rect(cornerRadius: 10))
    }

    private var label: some View {
        SearchResultCardLabel(title: title, subtitle: subtitle, size: size, isFavorite: libraryMetadata.isFavorite(item)) { artwork }
    }

    @ViewBuilder
    private var artwork: some View {
        switch item {
        case .artist(let artist):
            ArtworkView(
                seed: String(describing: artist.id),
                url: artist.artworkURL,
                cornerRadius: size.artworkSize / 2,
                targetSize: size.artworkSize
            )
            .frame(width: size.artworkSize, height: size.artworkSize)
        case .track(let track):
            ArtworkView(
                seed: track.id,
                url: track.artworkReference,
                cornerRadius: 0,
                targetSize: size.artworkSize
            )
            .frame(width: size.artworkSize, height: size.artworkSize)
            .overlay { playbackArtworkOverlay }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: 6))
            .musicArtworkSource(id: artworkSourceID)
        case .album(let album):
            ArtworkView(
                seed: String(describing: album.id),
                url: album.artworkURL,
                cornerRadius: 0,
                targetSize: size.artworkSize
            )
            .frame(width: size.artworkSize, height: size.artworkSize)
            .overlay { playbackArtworkOverlay }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: 6))
            .musicArtworkSource(id: artworkSourceID)
        }
    }

    private var playbackArtworkOverlay: some View {
        ZStack {
            if (isCurrent && player.isPlaybackActive) || showsControls {
                Color.black.opacity(showsControls ? 0.38 : 0.24)
            }

            if isCurrent, player.isPlaybackActive, !showsControls {
                AnimatedNowPlayingWaveform()
                    .foregroundStyle(.white)
            }
        }
        .animation(.easeInOut(duration: 0.14), value: showsControls)
        .animation(.easeInOut(duration: 0.14), value: player.isPlaying)
        .animation(.easeInOut(duration: 0.14), value: player.isPlaybackActive)
    }

    private var artworkPlaybackButton: some View {
        Button(action: playbackAction) {
            Group {
                if isLoadingPlayback {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(
                        systemName: isCurrent && player.isPlaying
                            ? "pause.fill"
                            : "play.fill"
                    )
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                }
            }
            .frame(width: size.artworkSize, height: size.artworkSize)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .focused($focusedControl, equals: .playback)
        .opacity(showsControls ? (canPlay ? 1 : 0.42) : 0)
        .allowsHitTesting(showsControls)
        .disabled(!canPlay || isLoadingPlayback)
        .animation(.easeInOut(duration: 0.14), value: showsControls)
        .accessibilityLabel(playbackAccessibilityLabel)
        .accessibilityValue(playbackAccessibilityValue)
        .accessibilityHint(isCurrent ? "切换播放状态" : "开始播放")
    }

    private var actionsMenuButton: some View {
        Group {
            if case .track(let track) = item {
                MusicTrackMenu(track: CatalogSearchImporter.transientTrack(from: track), play: playbackAction)
            } else {
        Menu {
            menuActions
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
            }
        }
        .focused($focusedControl, equals: .actions)
        .opacity(showsActions ? 1 : 0)
        .allowsHitTesting(showsActions)
        .animation(.easeInOut(duration: 0.14), value: showsControls)
        .help("更多\(title)操作")
        .accessibilityLabel("更多操作")
        .accessibilityValue(title)
        .accessibilityHint("显示可用操作")
    }

    @ViewBuilder
    private var menuActions: some View {
        switch item {
        case .artist(let artist):
            NavigationLink(value: Route.catalogArtist(artist)) {
                Label("查看艺人", systemImage: "person")
            }
        case .track(let track):
            Button(action: playbackAction) {
                Label(
                    isCurrent && player.isPlaying ? "暂停" : "播放",
                    systemImage: isCurrent && player.isPlaying ? "pause.fill" : "play.fill"
                )
            }

            Button {
                playNext(track)
            } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }

        case .album(let album):
            Button(action: playbackAction) {
                Label(
                    isCurrent && player.isPlaying ? "暂停" : "播放",
                    systemImage: isCurrent && player.isPlaying ? "pause.fill" : "play.fill"
                )
            }
            .disabled(!canPlay || isLoadingPlayback)

            Button {
                startAlbumPlayback(album, shuffled: true)
            } label: {
                Label("随机播放", systemImage: "shuffle")
            }
            .disabled(!canPlay || isLoadingPlayback)

            NavigationLink(value: Route.catalogAlbum(album)) {
                Label("查看专辑", systemImage: "square.stack")
            }
        }
    }

    private var title: String {
        switch item {
        case .artist(let artist): artist.name
        case .track(let track): track.title
        case .album(let album): album.title
        }
    }

    private var subtitle: String {
        switch item {
        case .artist:
            "艺人"
        case .track(let track):
            "歌曲 · \(track.artistName)"
        case .album(let album):
            "专辑 · \(album.artistNames.joined(separator: " / "))"
        }
    }

    private var supportsPlayback: Bool {
        if case .artist = item { return false }
        return true
    }

    private var showsControls: Bool {
        isHovering || focusedControl != nil
    }

    private var showsActions: Bool {
#if os(iOS)
        true
#else
        showsControls
#endif
    }

    private var isCurrent: Bool {
        switch item {
        case .artist:
            false
        case .track(let track):
            !player.hasAlbumQueueOrigin
                && player.currentTrack?.source == track.source
                && player.currentTrack?.playbackID == track.playbackID
        case .album(let album):
            player.queueOriginCatalogAlbumID == album.id
        }
    }

    private var canPlay: Bool {
        switch item {
        case .artist:
            false
        case .track:
            true
        case .album:
            true
        }
    }

    private var playbackAccessibilityLabel: String {
        isCurrent && player.isPlaying ? "暂停\(title)" : "播放\(title)"
    }

    private var playbackAccessibilityValue: String {
        guard isCurrent else { return "未播放" }
        if player.isPlaybackActive { return "正在播放" }
        return player.isPlaying ? "正在准备播放" : "已暂停"
    }

    private func playbackAction() {
        search.recordRecentResult(item)
        if isCurrent {
            if hasReachedEnd {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        switch item {
        case .artist:
            break
        case .track(let track):
            play(track)
        case .album(let album):
            startAlbumPlayback(album, shuffled: false)
        }
    }

    private var hasReachedEnd: Bool {
        isCurrent && !player.isPlaying && player.progress >= 0.999
    }

    private func play(_ track: MusicTrackSnapshot) {
        player.playCatalog(track, context: modelContext)
    }

    private func playNext(_ track: MusicTrackSnapshot) {
        let imported = CatalogSearchImporter.transientTrack(from: track)
        player.playNext(imported, context: modelContext)
    }

    private func startAlbumPlayback(_ album: MusicAlbumSnapshot, shuffled: Bool) {
        guard !isLoadingPlayback else { return }
        isLoadingPlayback = true
        let intent = player.beginPlaybackIntent()
        Task { await play(album, shuffled: shuffled, intent: intent) }
    }

    @MainActor
    private func play(_ album: MusicAlbumSnapshot, shuffled: Bool, intent: PlaybackIntent) async {
        defer { isLoadingPlayback = false }

        let resolvedSnapshots: [MusicTrackSnapshot]
        do {
            resolvedSnapshots = try await CatalogAlbumTrackResolver.resolve(
                album: album,
                seedTracks: sourceTracks,
                search: search
            )
        } catch is CancellationError {
            return
        } catch {
            guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else { return }
            present(error)
            return
        }
        guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else { return }
        let snapshots = shuffled ? resolvedSnapshots.shuffled() : resolvedSnapshots
        guard !snapshots.isEmpty else {
            errorMessage = "当前音乐服务没有返回这张专辑的歌曲。"
            isShowingError = true
            return
        }

        player.playCatalog(snapshots[0], in: snapshots, context: modelContext,
                           originCatalogAlbumID: album.id, originTitle: album.title, playbackIntent: intent)
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
