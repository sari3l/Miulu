import SwiftData
import SwiftUI

struct LibraryPlayablePlaylistCard: View {
    let playlist: Playlist
    var subtitle: String? = nil

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @State private var isLoadingPlayback = false
    @State private var isShowingError = false
    @State private var errorMessage = ""

    var body: some View {
        PlayableMediaCard(
            title: playlist.name,
            subtitle: resolvedSubtitle,
            seed: playlist.coverSeed,
            url: artworkURL,
            navigationValue: Route.playlist(playlist.localID),
            playbackState: playbackState,
            playbackAction: playbackAction,
            navigationAccessibilityLabel: "打开播放列表\(playlist.name)"
        )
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
                Task { await play(shuffled: true) }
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
        let count = max(playlist.remoteTrackCount, playlist.entries.count)
        return "\(count) 首歌曲"
    }

    private var artworkURL: String? {
        playlist.pictureID
            ?? playlist.orderedTracks.lazy.compactMap(\.coverURL).first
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

        Task { await play() }
    }

    @MainActor
    private func play(shuffled: Bool = false) async {
        guard !isLoadingPlayback else { return }
        isLoadingPlayback = true
        defer { isLoadingPlayback = false }

        do {
            if playlist.ownership == .account,
               playlist.orderedTracks.isEmpty || playlist.lastSyncedAt == nil {
                try await library.refreshAccountPlaylist(
                    playlist,
                    context: modelContext,
                    forceRefresh: true
                )
            }

            let tracks = shuffled
                ? playlist.orderedTracks.shuffled()
                : playlist.orderedTracks
            guard let first = tracks.first else {
                throw MusicServiceError.streamUnavailable
            }
            player.play(
                first,
                in: tracks,
                context: modelContext,
                originPlaylist: playlist
            )
        } catch is CancellationError {
            return
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}
