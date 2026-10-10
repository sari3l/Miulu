import SwiftData
import SwiftUI

struct LibraryPlayablePlaylistCard: View {
    let playlist: LibraryPlaylistValue
    var subtitle: String? = nil

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @State private var isLoadingPlayback = false
    @State private var isShowingError = false
    @State private var errorMessage = ""
    @State private var presentation = PlaylistCardPresentation()
    @LibraryRead private var libraryRead: LibraryReadSnapshot

    var body: some View {
        PlayableMediaCard(
            title: playlist.name,
            subtitle: resolvedSubtitle,
            seed: playlist.coverSeed,
            url: playlist.pictureID ?? presentation.artworkURL,
            navigationValue: Route.playlist(playlist.localID),
            playbackState: playbackState,
            playbackAction: playbackAction,
            navigationAccessibilityLabel: "打开播放列表\(playlist.name)"
        )
        .task(id: presentation.request(playlistID: playlist.localID, in: modelContext)) {
            await presentation.load(playlistID: playlist.localID, in: modelContext)
        }
        .unhighlightedContextMenu {
            Button(action: playbackAction) {
                Label(
                    isCurrent && player.isPlaying ? "暂停" : "播放",
                    systemImage: isCurrent && player.isPlaying
                        ? "pause.fill"
                        : "play.fill"
                )
            }

            Button {
                startLoading(shuffled: true)
            } label: {
                Label("随机播放", systemImage: "shuffle")
            }
            .disabled(isLoadingPlayback)
        }
        .alert("无法播放列表", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var playbackState: MediaCardPlaybackState {
        guard isCurrent else {
            return isLoadingPlayback ? .loading : .idle
        }
        if isLoadingPlayback || player.isResolving { return .loading }
        return player.isPlaying ? .playing : .paused
    }

    private var isCurrent: Bool {
        player.queueOriginPlaylistID == playlist.localID
    }

    private var resolvedSubtitle: String {
        if let subtitle, !subtitle.isEmpty { return subtitle }
        if !playlist.descriptionText.isEmpty { return playlist.descriptionText }
        let count = max(playlist.remoteTrackCount, presentation.entryCount)
        return "\(count) 首歌曲"
    }

    private func playbackAction() {
        if isCurrent {
            if !player.isPlaying, player.progress >= 0.999 {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        startLoading()
    }

    private func startLoading(shuffled: Bool = false) {
        guard !isLoadingPlayback else { return }
        isLoadingPlayback = true
        let intent = player.beginPlaybackIntent()
        Task { await play(shuffled: shuffled, intent: intent) }
    }

    @MainActor
    private func play(shuffled: Bool, intent: PlaybackIntent) async {
        defer { isLoadingPlayback = false }

        do {
            if playlist.ownership == .account,
               playlist.entryIDs.isEmpty || playlist.lastSyncedAt == nil {
                try await library.refreshAccountPlaylist(
                    playlist,
                    context: modelContext,
                    forceRefresh: true
                )
            }

            let snapshot = LibraryReadStore.shared(in: modelContext).snapshot
            guard let id = snapshot.resolve(.playlist, id: playlist.localID), let current = snapshot.playlistsByID[id] else { throw CancellationError() }
            let queue = current.orderedTracks(in: snapshot)
            let tracks = shuffled ? queue.shuffled() : queue
            try Task.checkCancellation()
            guard player.isCurrentPlaybackIntent(intent) else { return }
            guard let first = tracks.first else {
                throw MusicServiceError.streamUnavailable
            }
            player.play(
                first,
                in: tracks,
                context: modelContext,
                originPlaylist: playlist,
                playbackIntent: intent
            )
        } catch is CancellationError {
            return
        } catch {
            guard player.isCurrentPlaybackIntent(intent), !Task.isCancelled else { return }
            // The refresh owns its transaction; queue preparation is read-only
            // and must not roll back unrelated pending library edits.
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}
