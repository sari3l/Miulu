import SwiftData
import SwiftUI
struct LocalTopTracksSection: View {
    let title: String
    let tracks: [Track]
    let destination: Route

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: destination) {
                SectionTitleLabel(title: title)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(58), spacing: 6), count: 3),
                    spacing: 18
                ) {
                    ForEach(tracks.prefix(24)) { track in
                        LocalCompactTrackCell(track: track, playbackQueue: tracks)
                            .frame(width: 330)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 4)
            }
        }
    }
}

struct CatalogTopTracksSection: View {
    let title: String
    let tracks: [MusicTrackSnapshot]
    let destination: Route

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: destination) {
                SectionTitleLabel(title: title)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(58), spacing: 6), count: 3),
                    spacing: 18
                ) {
                    ForEach(tracks.prefix(24)) { track in
                        CatalogCompactTrackCell(track: track)
                            .frame(width: 330)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 4)
            }
        }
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

private struct LocalCompactTrackCell: View {
    let track: Track
    let playbackQueue: [Track]

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        Button {
            player.play(track, in: playbackQueue, context: modelContext)
        } label: {
            HStack(spacing: 10) {
                ArtworkView(
                    seed: track.coverSeed,
                    url: track.coverURL,
                    cornerRadius: 5,
                    showsNote: false,
                    targetSize: 54
                )
                .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(track.albumName.isEmpty ? track.artistName : track.albumName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放\(track.name)")
    }
}

private struct CatalogCompactTrackCell: View {
    let track: MusicTrackSnapshot

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        Button(action: play) {
            HStack(spacing: 10) {
                ArtworkView(
                    seed: track.id,
                    url: track.artworkReference,
                    cornerRadius: 5,
                    showsNote: false,
                    targetSize: 54
                )
                .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(track.album.isEmpty ? track.artistName : track.album)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放\(track.title)")
    }

    private func play() {
        do {
            let imported = try CatalogSearchImporter.track(from: track, in: modelContext)
            try modelContext.save()
            player.play(imported, context: modelContext)
        } catch {
            modelContext.rollback()
        }
    }
}

struct CatalogAlbumTrackRow: View {
    let track: MusicTrackSnapshot
    let playbackQueue: [MusicTrackSnapshot]
    let layout: PlaylistTrackLayout

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(TrackRowHoverState.self) private var hoverState
    @Environment(\.modelContext) private var modelContext
    @Query private var importedTracks: [Track]
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var errorMessage = ""
    @State private var isShowingError = false

    init(
        track: MusicTrackSnapshot,
        playbackQueue: [MusicTrackSnapshot],
        layout: PlaylistTrackLayout
    ) {
        self.track = track
        self.playbackQueue = playbackQueue
        self.layout = layout
        let sourceRaw = track.source.rawValue
        let playbackID = track.playbackID
        _importedTracks = Query(filter: #Predicate<Track> {
            $0.sourceRaw == sourceRaw && $0.playbackID == playbackID
        })
    }

    var body: some View {
        PlaylistTrackMetadataRow(
            artworkSeed: track.id,
            artworkURL: track.artworkReference,
            name: track.title,
            artistName: track.artistName,
            albumName: track.album,
            source: track.source,
            duration: track.duration,
            isFavorite: importedTracks.first?.isFavorite == true,
            layout: layout,
            isCurrent: isCurrent,
            isPlaying: isCurrent && player.isPlaying,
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
                        + PlaylistTrackColumnMetrics.contentHorizontalPadding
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
        .contextMenu { contextMenu }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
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
        Button(action: play) {
            Label("播放", systemImage: "play.fill")
        }

        Button(action: playNext) {
            Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button(action: toggleFavorite) {
            Label(
                importedTracks.first?.isFavorite == true ? "取消喜欢" : "喜欢",
                systemImage: importedTracks.first?.isFavorite == true
                    ? "heart.slash"
                    : "heart"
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

    private var addDestinations: [Playlist] {
        if let importedTrack = importedTracks.first {
            return library.eligibleDestinations(
                for: importedTrack,
                playlists: playlists
            )
        }
        return playlists.filter { playlist in
            playlist.canAddTracks
                && playlist.kind == .playlist
                && (playlist.ownership == .local || playlist.source == track.source)
        }
    }

    private func play() {
        do {
            let queue = try resolvedQueue()
            guard let imported = queue.first(where: {
                $0.source == track.source && $0.playbackID == track.playbackID
            }) else { return }
            try modelContext.save()
            player.play(imported, in: queue, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func togglePlayback() {
        if isCurrent {
            player.toggle()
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
        do {
            let imported = try resolvedTrack()
            try modelContext.save()
            player.playNext(imported, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func toggleFavorite() {
        do {
            let imported = try resolvedTrack()
            try library.toggleFavorite(imported, in: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func add(to playlist: Playlist) {
        Task { @MainActor in
            do {
                let imported = try resolvedTrack()
                try await library.add(imported, to: playlist, in: modelContext)
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func resolvedQueue() throws -> [Track] {
        try playbackQueue.map {
            try CatalogSearchImporter.track(from: $0, in: modelContext)
        }
    }

    private func resolvedTrack() throws -> Track {
        if let imported = importedTracks.first { return imported }
        return try CatalogSearchImporter.track(from: track, in: modelContext)
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
