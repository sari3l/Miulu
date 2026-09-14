import SwiftData
import SwiftUI

struct RemoteTrackRow: View {
    let result: MusicTrackSnapshot
    let playbackQueue: [MusicTrackSnapshot]
    let playbackQueueTitle: String?
    let presentation: TrackRowPresentation
    let showsBottomSeparator: Bool

    @Environment(SearchState.self) private var search
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(TrackRowHoverState.self) private var hoverState
    @Environment(\.modelContext) private var modelContext
    @Query private var importedTracks: [Track]
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var isShowingError = false
    @State private var errorMessage = ""
    @FocusState private var isAddFocused: Bool
    @FocusState private var isActionsFocused: Bool

    init(
        result: MusicTrackSnapshot,
        playbackQueue: [MusicTrackSnapshot] = [],
        playbackQueueTitle: String? = nil,
        presentation: TrackRowPresentation = .standard,
        showsBottomSeparator: Bool = false
    ) {
        self.result = result
        self.playbackQueue = playbackQueue
        self.playbackQueueTitle = playbackQueueTitle
        self.presentation = presentation
        self.showsBottomSeparator = showsBottomSeparator
        let sourceRaw = result.source.rawValue
        let playbackID = result.playbackID
        _importedTracks = Query(
            filter: #Predicate<Track> {
                $0.sourceRaw == sourceRaw && $0.playbackID == playbackID
            }
        )
    }

    var body: some View {
        Group {
            if presentation == .compact {
                CompactPlayableTrackRow(
                    artworkSeed: result.id,
                    artworkURL: result.artworkReference,
                    name: result.title,
                    subtitle: compactSubtitle,
                    isCurrent: isCurrent,
                    isPlaying: isCurrent && player.isPlaying,
                    isHovering: isHovering,
                    isInteractionFocused: isAddFocused || isActionsFocused,
                    showsBottomSeparator: showsBottomSeparator,
                    accessibilitySourceName: result.source.displayName,
                    play: play,
                    togglePlayback: togglePlayback
                ) {
                    addMenuButton
                } actionsControl: {
                    actionsMenuButton
                }
            } else {
                TrackMetadataRow(
                    artworkSeed: result.id,
                    artworkURL: result.artworkReference,
                    name: result.title,
                    artistName: result.artistName,
                    albumName: result.album,
                    duration: result.duration,
                    isFavorite: importedTrack?.isFavorite == true,
                    isCurrent: isCurrent,
                    isPlaying: isCurrent && player.isPlaying,
                    isHovering: isHovering,
                    showsFavoriteControl: false,
                    showsActionsSlot: true,
                    accessibilitySourceName: result.source.displayName,
                    play: play,
                    togglePlayback: togglePlayback,
                    toggleFavorite: toggleFavorite
                )
            }
        }
        .overlay(alignment: .trailing) {
            if presentation == .standard {
                actionsMenuButton
                    .padding(.trailing, 8)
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
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)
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

    private var hoverID: TrackRowHoverID {
        .remoteTrack(result.id)
    }

    private var isHovering: Bool {
        hoverState.isHovered(hoverID)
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
                importedTrack?.isFavorite == true ? "取消喜欢" : "喜欢",
                systemImage: importedTrack?.isFavorite == true ? "heart.slash" : "heart"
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

    private var importedTrack: Track? {
        importedTracks.first
    }

    private var isCurrent: Bool {
        player.currentTrack?.source == result.source
            && player.currentTrack?.playbackID == result.playbackID
    }

    private var addDestinations: [Playlist] {
        if let importedTrack {
            return library.eligibleDestinations(
                for: importedTrack,
                playlists: playlists
            )
        }

        return playlists.filter { playlist in
            playlist.canAddTracks
                && playlist.kind == .playlist
                && (playlist.ownership == .local || playlist.source == result.source)
        }
    }

    private func play() {
        search.recordRecentResult(.track(result))
        do {
            let queue = try resolvedQueue()
            guard let track = queue.first(where: {
                $0.source == result.source && $0.playbackID == result.playbackID
            }) else { return }
            try modelContext.save()
            player.play(
                track,
                in: queue,
                context: modelContext,
                originTitle: playbackQueueTitle
            )
        } catch {
            modelContext.rollback()
            present(error)
        }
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
        do {
            let track = try resolvedTrack()
            try modelContext.save()
            player.playNext(track, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func toggleFavorite() {
        do {
            let track = try resolvedTrack()
            try library.toggleFavorite(track, in: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func add(to playlist: Playlist) {
        Task { @MainActor in
            do {
                let track = try resolvedTrack()
                try await library.add(track, to: playlist, in: modelContext)
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func resolvedTrack() throws -> Track {
        if let importedTrack { return importedTrack }
        return try CatalogSearchImporter.track(from: result, in: modelContext)
    }

    private func resolvedQueue() throws -> [Track] {
        guard !playbackQueue.isEmpty else { return [try resolvedTrack()] }
        return try playbackQueue.map {
            try CatalogSearchImporter.track(from: $0, in: modelContext)
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
