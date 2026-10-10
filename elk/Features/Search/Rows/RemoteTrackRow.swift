import SwiftData
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct RemoteTrackRow: View {
    let result: MusicTrackSnapshot
    let playbackQueue: [MusicTrackSnapshot]
    let playbackQueueTitle: String?
    let presentation: TrackRowPresentation
    let showsBottomSeparator: Bool
    let originRemotePlaylistID: String?
    let recordsSearchHistory: Bool
    let albumTrackNumber: Int?
    let originCatalogAlbumID: CatalogEntityID?

    @Environment(SearchState.self) private var search
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @State private var isHovering = false
    @Environment(\.modelContext) private var modelContext
    @Environment(\.catalogLibraryMetadata) private var metadata
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] { libraryRead.playlistsByName }
    @State private var isShowingError = false
    @State private var errorMessage = ""
    @State private var playlistCreation: PlaylistCreationRequest?
    @FocusState private var isAddFocused: Bool
    @FocusState private var isActionsFocused: Bool

    init(
        result: MusicTrackSnapshot,
        playbackQueue: [MusicTrackSnapshot] = [],
        playbackQueueTitle: String? = nil,
        presentation: TrackRowPresentation = .standard,
        showsBottomSeparator: Bool = false,
        originRemotePlaylistID: String? = nil,
        recordsSearchHistory: Bool = true,
        albumTrackNumber: Int? = nil,
        originCatalogAlbumID: CatalogEntityID? = nil
    ) {
        self.result = result
        self.playbackQueue = playbackQueue
        self.playbackQueueTitle = playbackQueueTitle
        self.presentation = presentation
        self.showsBottomSeparator = showsBottomSeparator
        self.originRemotePlaylistID = originRemotePlaylistID
        self.recordsSearchHistory = recordsSearchHistory
        self.albumTrackNumber = albumTrackNumber
        self.originCatalogAlbumID = originCatalogAlbumID
    }

    var body: some View {
        Group {
            if presentation == .compact {
                CompactPlayableTrackRow(
                    artworkSeed: result.id,
                    artworkURL: result.artworkReference,
                    name: MusicDisplayText.simplified(result.title),
                    subtitle: MusicDisplayText.simplified(compactSubtitle),
                    isCurrent: isCurrent,
                    isPlaying: isCurrent && player.isPlaying,
                    isPlaybackActive: isCurrent && player.isPlaybackActive,
                    isHovering: isHovering,
                    isInteractionFocused: isAddFocused || isActionsFocused,
                    showsBottomSeparator: showsBottomSeparator,
                    play: play,
                    togglePlayback: togglePlayback
                ) {
                    addMenuButton
                } actionsControl: {
                    actionsMenuButton
                }
            } else {
#if os(iOS)
                mobileRow
#else
                TrackMetadataRow(
                    artworkSeed: result.id,
                    artworkURL: result.artworkReference,
                    name: MusicDisplayText.simplified(result.title),
                    artistName: MusicDisplayText.simplified(result.artistName),
                    albumName: MusicDisplayText.simplified(result.album),
                    duration: result.displayDuration,
                    isFavorite: metadata.isFavorite(.track(result)),
                    isCurrent: isCurrent,
                    isPlaying: isCurrent && player.isPlaying,
                    isPlaybackActive: isCurrent && player.isPlaybackActive,
                    isHovering: isHovering,
                    showsFavoriteControl: false,
                    showsActionsSlot: true,
                    play: play,
                    togglePlayback: togglePlayback,
                    toggleFavorite: toggleFavorite
                )
#endif
            }
        }
        .overlay(alignment: .trailing) {
#if !os(iOS)
            if presentation == .standard {
                actionsMenuButton
                    .padding(.trailing, 8)
            }
#endif
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onDisappear { isHovering = false }
        .unhighlightedContextMenu { contextMenu }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .playlistCreationSheet(item: $playlistCreation)
    }

#if os(iOS)
    private var mobileRow: some View {
        HStack(spacing: 8) {
            if albumTrackNumber == nil {
                IOSNowPlayingArtworkButton(title: result.title, isCurrent: isCurrent, play: play) {
                    ArtworkView(seed: result.id, url: result.artworkReference,
                                cornerRadius: 5, targetSize: 56)
                        .frame(width: 56, height: 56)
                }
                .padding(.trailing, 6)
            }
            Button(action: togglePlayback) {
                HStack(spacing: 14) {
                    if let albumTrackNumber {
                        Text("\(albumTrackNumber)")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        FavoriteTrackTitle(title: MusicDisplayText.simplified(result.title),
                                           isFavorite: metadata.isFavorite(.track(result)))
                            .font(.body)
                            .foregroundStyle(.primary)
                        if albumTrackNumber == nil {
                            Text("歌曲 · \(MusicDisplayText.simplified(result.artistName))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(isCurrent && player.isPlaying ? "暂停" : "播放")\(result.title)")
            .accessibilityValue(metadata.isFavorite(.track(result)) ? "\(result.artistName)，已喜欢" : result.artistName)

            actionsMenuButton
        }
        .padding(.vertical, 10)
    }
#endif

    @ViewBuilder
    private var actionsMenuButton: some View {
#if os(iOS)
        IOSPlayerMenuButton(symbol: "ellipsis", accessibilityTitle: "更多歌曲操作") {
            makeActionsMenu()
        }
        .frame(width: actionTargetSize, height: actionTargetSize)
        .accessibilityValue(result.title)
#else
        Menu {
            contextMenu
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: actionTargetSize, height: actionTargetSize)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($isActionsFocused)
        .opacity(showsControls ? 1 : 0)
        .allowsHitTesting(showsControls)
        .animation(
            showsControls ? .easeInOut(duration: 0.14) : nil,
            value: showsControls
        )
        .help("更多歌曲操作")
        .accessibilityLabel("更多歌曲操作")
        .accessibilityValue(result.title)
#endif
    }

#if os(iOS)
    private func makeActionsMenu() -> UIMenu {
        let playing = isCurrent && player.isPlaying
        let favorite = metadata.isFavorite(.track(result))
        let destinationActions = PlaylistDestinationMenuContent.uiElements(destinations: addDestinations,
            onCreate: createPlaylist, onAdd: add)
        return UIMenu(children: [
            UIAction(title: playing ? "暂停" : "播放", image: UIImage(systemName: playing ? "pause.fill" : "play.fill")) { _ in togglePlayback() },
            UIAction(title: "下一首播放", image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")) { _ in playNext() },
            UIAction(title: favorite ? "取消喜欢" : "喜欢", image: UIImage(systemName: favorite ? "star.slash" : "star")) { _ in toggleFavorite() },
            UIMenu(title: "添加到", image: UIImage(systemName: "text.badge.plus"), children: destinationActions),
        ])
    }
#endif

    private var actionTargetSize: CGFloat {
#if os(iOS)
        44
#else
        28
#endif
    }

    private var addMenuButton: some View {
        Menu {
            addDestinationMenuContent
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($isAddFocused)
        .opacity(showsControls ? 1 : 0)
        .allowsHitTesting(showsControls)
        .animation(
            showsControls ? .easeInOut(duration: 0.14) : nil,
            value: showsControls
        )
        .help("添加到歌单")
        .accessibilityLabel("添加到歌单")
        .accessibilityValue(result.title)
    }

    private var showsControls: Bool {
#if os(macOS)
        isHovering || isAddFocused || isActionsFocused
#else
        true
#endif
    }



    private var compactSubtitle: String {
        result.album.isEmpty ? result.artistName : result.album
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
                metadata.isFavorite(.track(result)) ? "取消喜欢" : "喜欢",
                systemImage: metadata.isFavorite(.track(result)) ? "star.slash" : "star"
            )
        }

        Menu {
            addDestinationMenuContent
        } label: {
            Label("添加到", systemImage: "text.badge.plus")
        }
    }

    @ViewBuilder
    private var addDestinationMenuContent: some View {
        PlaylistDestinationMenuContent(destinations: addDestinations,
            onCreate: createPlaylist, onAdd: add)
    }

    private func createPlaylist() {
        playlistCreation = PlaylistCreationRequest(track: CatalogSearchImporter.transientTrack(from: result))
    }

    private var isCurrent: Bool {
        player.currentTrack?.source == result.source
            && player.currentTrack?.playbackID == result.playbackID
    }

    private var addDestinations: [LibraryPlaylistValue] {
        playlists.filter { playlist in
            playlist.canAddTracks
                && playlist.kind == .playlist
                && (playlist.ownership == .local || playlist.source == result.source)
                && !metadata.contains(result: result, playlistID: playlist.localID,
                                      ownership: playlist.ownership)
        }
    }

    private func play() {
        if recordsSearchHistory { search.recordRecentResult(.track(result)) }
        player.playCatalog(result, in: playbackQueue, context: modelContext,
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

    private func playNext() {
        let track = CatalogSearchImporter.transientTrack(from: result)
        let sourceContext = PlaybackSourceContext.catalog(albumID: originCatalogAlbumID,
            playlistID: originRemotePlaylistID, trackSource: result.source)
        player.playNext(track, context: modelContext,
                        preferredSource: sourceContext.preferredSource(for: result.source))
    }

    private func toggleFavorite() {
        let imported = CatalogSearchImporter.transientTrack(from: result)
        Task { @MainActor in
            do { try await library.toggleFavorite(imported, in: modelContext) }
            catch is CancellationError { return }
            catch { present(error) }
        }
    }

    private func add(to playlist: LibraryPlaylistValue) {
        Task { @MainActor in
            do {
                let track = CatalogSearchImporter.transientTrack(from: result)
                try await library.add(track, to: playlist, in: modelContext)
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
