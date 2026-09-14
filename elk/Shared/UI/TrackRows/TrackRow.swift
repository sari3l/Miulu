import SwiftUI
import SwiftData

enum TrackRowPresentation: Equatable {
    case standard
    case compact
}

struct TrackRow: View {
    let track: Track
    var index: Int? = nil
    var playbackQueue: [Track] = []
    var playbackQueueTitle: String? = nil
    var currentPlaylist: Playlist? = nil
    var playlistEntry: PlaylistEntry? = nil
    var showsSourceBadge = false
    var playsWithinCurrentQueue = false
    var playlistLayout: PlaylistTrackLayout? = nil
    var presentation: TrackRowPresentation = .standard
    var showsBottomSeparator = false

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(TrackRowHoverState.self) private var hoverState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var errorMessage = ""
    @State private var isShowingError = false
    @FocusState private var isAddFocused: Bool
    @FocusState private var isActionsFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let playlistLayout {
                PlaylistTrackMetadataRow(
                    artworkSeed: track.sourceIdentity,
                    artworkURL: track.coverURL,
                    name: track.name,
                    artistName: track.artistName,
                    albumName: track.albumName,
                    source: track.source,
                    duration: track.duration,
                    isFavorite: track.isFavorite,
                    layout: playlistLayout,
                    isCurrent: isCurrent,
                    isPlaying: isCurrent && player.isPlaying,
                    isHovering: isHovering,
                    play: play,
                    togglePlayback: togglePlayback,
                    restart: restart,
                    toggleFavorite: toggleFavorite
                )
            } else if presentation == .compact {
                CompactPlayableTrackRow(
                    artworkSeed: track.sourceIdentity,
                    artworkURL: track.coverURL,
                    name: track.name,
                    subtitle: compactSubtitle,
                    isCurrent: isCurrent,
                    isPlaying: isCurrent && player.isPlaying,
                    isHovering: isHovering,
                    isInteractionFocused: isAddFocused || isActionsFocused,
                    showsBottomSeparator: showsBottomSeparator,
                    accessibilitySourceName: track.source.displayName,
                    play: play,
                    togglePlayback: togglePlayback
                ) {
                    addMenuButton
                } actionsControl: {
                    actionsMenuButton
                }
            } else {
                TrackMetadataRow(
                    artworkSeed: track.sourceIdentity,
                    artworkURL: track.coverURL,
                    name: track.name,
                    artistName: track.artistName,
                    albumName: track.albumName,
                    duration: track.duration,
                    isFavorite: track.isFavorite,
                    isCurrent: isCurrent,
                    isPlaying: isCurrent && player.isPlaying,
                    isHovering: isHovering,
                    index: index,
                    sourceName: showsSourceBadge ? track.source.displayName : nil,
                    showsActionsSlot: true,
                    accessibilitySourceName: track.source.displayName,
                    play: play,
                    togglePlayback: togglePlayback,
                    toggleFavorite: toggleFavorite
                )
            }
        }
        .overlay(alignment: .trailing) {
            if presentation == .standard || playlistLayout != nil {
                actionsMenuButton
                    .padding(.trailing, actionsTrailingPadding)
            }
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
    }

    private var actionsMenuButton: some View {
        Menu {
            contextMenu
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(
                    playlistLayout != nil && isCurrent ? Color.white : Color.primary
                )
                .frame(
                    width: PlaylistTrackColumnMetrics.actionsWidth,
                    height: 28
                )
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($isActionsFocused)
        .opacity(showsActionsMenu ? 1 : 0)
        .allowsHitTesting(showsActionsMenu)
        .animation(
            showsActionsMenu ? .easeInOut(duration: 0.14) : nil,
            value: showsActionsMenu
        )
        .help("更多歌曲操作")
        .accessibilityLabel("更多歌曲操作")
        .accessibilityValue(track.name)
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
        .opacity(showsCompactControls ? 1 : 0)
        .allowsHitTesting(showsCompactControls)
        .animation(
            showsCompactControls ? .easeInOut(duration: 0.14) : nil,
            value: showsCompactControls
        )
        .help("添加到歌单")
        .accessibilityLabel("添加到歌单")
        .accessibilityValue(track.name)
    }

    private var showsActionsMenu: Bool {
#if os(macOS)
        playlistLayout != nil || isHovering || isActionsFocused
#else
        true
#endif
    }

    private var showsCompactControls: Bool {
#if os(macOS)
        isHovering || isAddFocused || isActionsFocused
#else
        true
#endif
    }

    private var hoverID: TrackRowHoverID {
        if let playlistEntry {
            return .playlistEntry(playlistEntry.localID)
        }
        return .localTrack(track.localID)
    }

    private var isHovering: Bool {
        hoverState.isHovered(hoverID)
    }

    private var actionsTrailingPadding: CGFloat {
        if playlistLayout != nil {
            return PlaylistTrackColumnMetrics.outerHorizontalPadding
                + PlaylistTrackColumnMetrics.contentTrailingPadding
        }
        return 8
    }

    private var compactSubtitle: String {
        track.albumName.isEmpty ? track.artistName : track.albumName
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button(action: togglePlayback) {
            Label(
                isCurrent && player.isPlaying ? "暂停" : "播放",
                systemImage: isCurrent && player.isPlaying ? "pause.fill" : "play.fill"
            )
        }

        if track.playbackVariants.count > 1 {
            Menu("使用来源播放") {
                ForEach(track.playbackVariants) { variant in
                    Button(variant.source.displayName) {
                        let queue = (playbackQueue.isEmpty ? [track] : playbackQueue).map {
                            $0.libraryIdentity == track.libraryIdentity ? variant : $0
                        }
                        player.play(variant, in: queue, context: modelContext, originTitle: playbackQueueTitle)
                    }
                }
            }
        }

        Button(action: playNext) {
            Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button(action: toggleFavorite) {
            Label(
                track.isFavorite ? "取消喜欢" : "喜欢",
                systemImage: track.isFavorite ? "heart.slash" : "heart"
            )
        }

        Menu {
            addDestinationMenuContent
        } label: {
            Label("添加到", systemImage: "text.badge.plus")
        }

        if canMoveEntry {
            Menu {
                if moveDestinations.isEmpty {
                    Text("没有可移动到的歌单")
                        .disabled(true)
                } else {
                    ForEach(moveDestinations) { playlist in
                        Button(playlist.name) {
                            move(to: playlist)
                        }
                    }
                }
            } label: {
                Label("移动到", systemImage: "arrow.right.square")
            }
        }

        if canRemoveEntry {
            Divider()
            Button(role: .destructive, action: removeFromPlaylist) {
                Label("从歌单中删除", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var addDestinationMenuContent: some View {
        if addDestinations.isEmpty {
            Text("没有可添加的歌单")
                .disabled(true)
        } else {
            ForEach(addDestinations) { playlist in
                Button(playlist.name) {
                    add(to: playlist)
                }
            }
        }
    }

    private var isCurrent: Bool {
        player.currentTrack?.localID == track.localID
    }

    private var addDestinations: [Playlist] {
        library.eligibleDestinations(for: track, playlists: playlists)
            .filter { $0.localID != currentPlaylist?.localID }
    }

    private var moveDestinations: [Playlist] {
        addDestinations.filter { playlist in
            playlist.kind == .playlist
                && (playlist.ownership == .local || playlist.source == track.source)
        }
    }

    private var canMoveEntry: Bool {
        currentPlaylist?.canMoveEntries == true && playlistEntry != nil
    }

    private var canRemoveEntry: Bool {
        currentPlaylist?.canRemoveEntries == true && playlistEntry != nil
    }

    private func play() {
        if playsWithinCurrentQueue {
            player.playFromCurrentQueue(track, context: modelContext)
            return
        }
        player.play(
            track,
            in: playbackQueue,
            context: modelContext,
            originPlaylist: currentPlaylist,
            originTitle: playbackQueueTitle
        )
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
        player.playNext(track, context: modelContext)
    }

    private func toggleFavorite() {
        do {
            try library.toggleFavorite(track, in: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func add(to playlist: Playlist) {
        Task { @MainActor in
            do {
                try await library.add(track, to: playlist, in: modelContext)
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func move(to playlist: Playlist) {
        guard let currentPlaylist, let playlistEntry else { return }
        Task { @MainActor in
            do {
                try await library.move(
                    playlistEntry,
                    from: currentPlaylist,
                    to: playlist,
                    in: modelContext
                )
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func removeFromPlaylist() {
        guard let currentPlaylist, let playlistEntry else { return }
        Task { @MainActor in
            do {
                try await library.remove(
                    playlistEntry,
                    from: currentPlaylist,
                    in: modelContext
                )
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
