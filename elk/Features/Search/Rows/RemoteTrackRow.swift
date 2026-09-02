import SwiftData
import SwiftUI

struct RemoteTrackRow: View {
    let result: MusicTrackSnapshot

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(TrackRowHoverState.self) private var hoverState
    @Environment(\.modelContext) private var modelContext
    @Query private var importedTracks: [Track]
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var isShowingError = false
    @State private var errorMessage = ""
    @FocusState private var isActionsFocused: Bool

    init(result: MusicTrackSnapshot) {
        self.result = result
        let sourceRaw = result.source.rawValue
        let playbackID = result.playbackID
        _importedTracks = Query(
            filter: #Predicate<Track> {
                $0.sourceRaw == sourceRaw && $0.playbackID == playbackID
            }
        )
    }

    var body: some View {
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
        .overlay(alignment: .trailing) {
            actionsMenuButton
                .padding(.trailing, 8)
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
        .contextMenu { contextMenu }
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
        .animation(.easeInOut(duration: 0.14), value: showsControls)
        .help("更多歌曲操作")
        .accessibilityLabel("更多歌曲操作")
        .accessibilityValue(result.title)
    }

    private var showsControls: Bool {
#if os(macOS)
        isHovering || isActionsFocused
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
        } label: {
            Label("添加到", systemImage: "text.badge.plus")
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
        do {
            let track = try resolvedTrack()
            try modelContext.save()
            player.play(track, context: modelContext)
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

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
