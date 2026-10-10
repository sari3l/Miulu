import SwiftData
import SwiftUI

enum ArtistRankingLayout {
    static let rowHeight: CGFloat = 58
    static let rowSpacing: CGFloat = 6
    static let rowCount = 3
    static let bottomInset: CGFloat = 4
    static let contentHeight = rowHeight * CGFloat(rowCount) + rowSpacing * CGFloat(rowCount - 1) + bottomInset
}

struct LocalTopTracksSection: View {
    let title: String
    let tracks: [Track]
    let destination: Route

    var body: some View {
        let visibleTracks = tracks.prefix(24)

        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: destination) {
                SectionTitleLabel(title: title)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(ArtistRankingLayout.rowHeight), spacing: ArtistRankingLayout.rowSpacing), count: ArtistRankingLayout.rowCount),
                    spacing: 18
                ) {
                    ForEach(visibleTracks.enumerated(), id: \.element.localID) { index, track in
                        TrackRow(
                            track: track,
                            playbackQueue: tracks,
                            playbackQueueTitle: title,
                            presentation: .compact,
                            showsBottomSeparator: showsSeparator(
                                after: index,
                                itemCount: visibleTracks.count
                            )
                        )
                            .frame(width: 330)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, ArtistRankingLayout.bottomInset)
            }
            .frame(height: ArtistRankingLayout.contentHeight, alignment: .top)
        }
    }

    private func showsSeparator(after index: Int, itemCount: Int) -> Bool {
        index % 3 < 2 && index + 1 < itemCount
    }
}

struct CatalogTopTracksSection: View {
    let title: String
    let tracks: [MusicTrackSnapshot]
    let destination: Route
    var horizontalInset: CGFloat = 20

    var body: some View {
        let visibleTracks = tracks.prefix(24)

        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: destination) {
                SectionTitleLabel(title: title)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, horizontalInset)

#if os(iOS)
            VStack(spacing: 0) {
                ForEach(Array(visibleTracks.prefix(4))) { track in
                    RemoteTrackRow(result: track, playbackQueue: tracks, playbackQueueTitle: title,
                                   recordsSearchHistory: false)
                }
            }
            .padding(.horizontal, horizontalInset)
#else
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(ArtistRankingLayout.rowHeight), spacing: ArtistRankingLayout.rowSpacing), count: ArtistRankingLayout.rowCount),
                    spacing: 18
                ) {
                    ForEach(visibleTracks.enumerated(), id: \.element.id) { index, track in
                        RemoteTrackRow(
                            result: track,
                            playbackQueue: tracks,
                            playbackQueueTitle: title,
                            presentation: .compact,
                            showsBottomSeparator: showsSeparator(
                                after: index,
                                itemCount: visibleTracks.count
                            )
                        )
                            .frame(width: 330)
                    }
                }
                .padding(.horizontal, horizontalInset)
                .padding(.bottom, ArtistRankingLayout.bottomInset)
            }
            .frame(height: ArtistRankingLayout.contentHeight, alignment: .top)
#endif
        }
    }

    private func showsSeparator(after index: Int, itemCount: Int) -> Bool {
        index % 3 < 2 && index + 1 < itemCount
    }
}

private struct SectionTitleLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 7) {
            Text(title)
                .font(.title2.weight(.bold))
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

struct CatalogAlbumTrackRow: View {
    let track: MusicTrackSnapshot
    let playbackQueue: [MusicTrackSnapshot]
    let playbackQueueTitle: String
    let layout: PlaylistTrackLayout
    let originRemotePlaylistID: String?
    let originCatalogAlbumID: CatalogEntityID?

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(TrackRowHoverState.self) private var hoverState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.catalogLibraryMetadata) private var metadata
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] { libraryRead.playlistsByName }
    @State private var errorMessage = ""
    @State private var isShowingError = false
    @State private var playlistCreation: PlaylistCreationRequest?

    init(
        track: MusicTrackSnapshot,
        playbackQueue: [MusicTrackSnapshot],
        playbackQueueTitle: String,
        layout: PlaylistTrackLayout,
        originRemotePlaylistID: String? = nil,
        originCatalogAlbumID: CatalogEntityID? = nil
    ) {
        self.track = track
        self.playbackQueue = playbackQueue
        self.playbackQueueTitle = playbackQueueTitle
        self.layout = layout
        self.originRemotePlaylistID = originRemotePlaylistID
        self.originCatalogAlbumID = originCatalogAlbumID

    }

    var body: some View {
        PlaylistTrackMetadataRow(
            artworkSeed: track.id,
            artworkURL: track.artworkReference,
            name: track.title,
            artistName: track.artistName,
            albumName: track.album,
            duration: track.duration,
            isFavorite: metadata.isFavorite(.track(track)),
            layout: layout,
            isCurrent: isCurrent,
            isPlaying: isCurrent && player.isPlaying,
            isPlaybackActive: isCurrent && player.isPlaybackActive,
            isHovering: isHovering,
            play: play,
            togglePlayback: togglePlayback,
            restart: restart,
            toggleFavorite: toggleFavorite
        )
        .overlay(alignment: .trailing) {
            actionsMenuButton
                .padding(
                    .trailing,
                    PlaylistTrackColumnMetrics.outerHorizontalPadding
                        + PlaylistTrackColumnMetrics.contentTrailingPadding
                )
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoverState.setHovered(hoverID)
            } else {
                hoverState.clearHovered(hoverID)
            }
        }
        .onDisappear {
            hoverState.clearHovered(hoverID)
        }
        .unhighlightedContextMenu { contextMenu }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .playlistCreationSheet(item: $playlistCreation)
    }

    private var isCurrent: Bool {
        player.currentTrack?.source == track.source
            && player.currentTrack?.playbackID == track.playbackID
    }

    private var hoverID: TrackRowHoverID {
        .remoteTrack(track.id)
    }

    private var isHovering: Bool {
        hoverState.isHovered(hoverID)
    }

    private var actionsMenuButton: some View {
        Menu {
            contextMenu
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(isCurrent ? Color.white : Color.primary)
                .frame(
                    width: PlaylistTrackColumnMetrics.actionsWidth,
                    height: 28
                )
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多歌曲操作")
        .accessibilityLabel("更多歌曲操作")
        .accessibilityValue(track.title)
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button(action: togglePlayback) {
            Label(
                isCurrent && player.isPlaying ? "暂停" : "播放",
                systemImage: isCurrent && player.isPlaying ? "pause.fill" : "play.fill"
            )
        }

        Button(action: playNext) {
            Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button(action: toggleFavorite) {
            Label(
                metadata.isFavorite(.track(track)) ? "取消喜欢" : "喜欢",
                systemImage: metadata.isFavorite(.track(track))
                    ? "star.slash"
                    : "star"
            )
        }

        Menu {
            PlaylistDestinationMenuContent(destinations: addDestinations,
                onCreate: { playlistCreation = PlaylistCreationRequest(track: CatalogSearchImporter.transientTrack(from: track)) },
                onAdd: add)
        } label: {
            Label("添加到", systemImage: "text.badge.plus")
        }
    }

    private var addDestinations: [LibraryPlaylistValue] {
        return playlists.filter { playlist in
            playlist.canAddTracks
                && playlist.kind == .playlist
                && (playlist.ownership == .local || playlist.source == track.source)
                && !metadata.contains(result: track, playlistID: playlist.localID, ownership: playlist.ownership)
        }
    }

    private func play() {
        player.playCatalog(track, in: playbackQueue, context: modelContext,
                           originRemotePlaylistID: originRemotePlaylistID,
                           originCatalogAlbumID: originCatalogAlbumID, originTitle: playbackQueueTitle)
    }

    private func togglePlayback() {
        if isCurrent {
            if !player.isPlaying, player.progress >= 0.999 {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
        } else {
            play()
        }
    }

    private func restart() {
        if isCurrent {
            player.restartCurrentTrack()
        } else {
            play()
        }
    }

    private func playNext() {
        let imported = CatalogSearchImporter.transientTrack(from: track)
        let sourceContext = PlaybackSourceContext.catalog(albumID: originCatalogAlbumID,
            playlistID: originRemotePlaylistID, trackSource: track.source)
        player.playNext(imported, context: modelContext,
                        preferredSource: sourceContext.preferredSource(for: track.source))
    }

    private func toggleFavorite() {
        let imported = CatalogSearchImporter.transientTrack(from: track)
        Task { @MainActor in
            do { try await library.toggleFavorite(imported, in: modelContext) }
            catch is CancellationError { return }
            catch { present(error) }
        }
    }

    private func add(to playlist: LibraryPlaylistValue) {
        Task { @MainActor in
            do {
                let imported = CatalogSearchImporter.transientTrack(from: track)
                try await library.add(imported, to: playlist, in: modelContext)
            } catch is CancellationError {
                return
            } catch {
                present(error)
            }
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
