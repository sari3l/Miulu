import SwiftData
import SwiftUI

struct HomeTrackQueueDetailView: View {
    let route: HomeTrackQueueRoute

    var body: some View {
        HomeRecommendationTrackList(
            title: route.title,
            subtitle: route.subtitle,
            source: route.source,
            artworkSeed: route.artworkSeed,
            artworkURL: route.artworkURL,
            tracks: route.tracks,
            phase: route.tracks.isEmpty ? .empty : .loaded,
            playbackOrigin: .trackQueue,
            retry: nil
        )
    }
}

struct HomeRemotePlaylistDetailView: View {
    let playlist: MusicPlaylistSnapshot
    var isPublicCatalog = false
    @Environment(SearchState.self) private var search

    @Environment(MusicAccountStore.self) private var accounts
    @State private var tracks: [MusicTrackSnapshot] = []
    @State private var phase = HomeRecommendationDetailPhase.loading
    @State private var retryRevision = 0

    var body: some View {
        HomeRecommendationTrackList(
            title: playlist.title,
            subtitle: playlist.subtitle,
            source: playlist.source,
            artworkSeed: playlist.id,
            artworkURL: playlist.artworkURL,
            tracks: tracks,
            phase: phase,
            playbackOrigin: .remotePlaylist(playlist.id),
            retry: retry
        )
        .task(id: loadRequestID) {
            await loadTracks()
        }
    }

    private var loadRequestID: String {
        "\(playlist.id):\(retryRevision)"
    }

    private func retry() {
        retryRevision += 1
    }

    private func loadTracks() async {
        phase = .loading
        do {
            let loadedTracks = try await isPublicCatalog
                ? search.publicPlaylistTracks(for: playlist)
                : accounts.playlistTracks(for: playlist)
            try Task.checkCancellation()
            tracks = CatalogCollectionSupport.uniqued(loadedTracks, by: \.id)
            phase = tracks.isEmpty ? .empty : .loaded
        } catch is CancellationError {
            guard !Task.isCancelled else { return }
            tracks = []
            phase = .failed("登录状态已发生变化，请重试加载。")
        } catch {
            tracks = []
            phase = .failed(error.localizedDescription)
        }
    }
}

private enum HomeRecommendationDetailPhase: Equatable {
    case loading
    case loaded
    case empty
    case failed(String)
}

private enum HomeRecommendationPlaybackOrigin: Hashable {
    case trackQueue
    case remotePlaylist(String)

    var remotePlaylistID: String? {
        guard case .remotePlaylist(let id) = self else { return nil }
        return id
    }
}

private struct HomeRecommendationTrackList: View {
    let title: String
    let subtitle: String
    let source: CatalogSource
    let artworkSeed: String
    let artworkURL: String?
    let tracks: [MusicTrackSnapshot]
    let phase: HomeRecommendationDetailPhase
    let playbackOrigin: HomeRecommendationPlaybackOrigin
    let retry: (() -> Void)?

    var body: some View {
        let layout = PlaylistTrackLayout(content: .regular, ownership: .account)

        List {
            HomeRecommendationHeroHeader(
                title: title,
                subtitle: subtitle,
                source: source,
                artworkSeed: artworkSeed,
                artworkURL: artworkURL,
                tracks: tracks,
                playbackOrigin: playbackOrigin
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if !tracks.isEmpty {
                PlaylistTrackColumnHeader(layout: layout)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            ForEach(tracks) { track in
                CatalogAlbumTrackRow(
                    track: track,
                    playbackQueue: tracks,
                    playbackQueueTitle: title,
                    layout: layout,
                    originRemotePlaylistID: playbackOrigin.remotePlaylistID
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            if tracks.isEmpty {
                HomeRecommendationLoadStateRow(
                    phase: phase,
                    retry: retry
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            if !tracks.isEmpty {
                TrackCollectionSummary(
                    trackCount: tracks.count,
                    totalDuration: tracks.reduce(0) { partialResult, track in
                        partialResult + max(0, track.duration)
                    }
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .navigationTitle(title)
    }
}

private struct HomeRecommendationLoadStateRow: View {
    let phase: HomeRecommendationDetailPhase
    let retry: (() -> Void)?

    var body: some View {
        VStack {
            switch phase {
            case .loading:
                PlaylistTrackListSkeleton(
                    layout: PlaylistTrackLayout(
                        content: .regular,
                        ownership: .account
                    )
                )
            case .failed(let message):
                VStack(spacing: 12) {
                    ContentUnavailableView(
                        "推荐歌曲加载失败",
                        systemImage: "exclamationmark.triangle",
                        description: Text(message)
                    )
                    if let retry {
                        Button("重试加载", action: retry)
                            .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 280)
                .padding(24)
            case .empty:
                ContentUnavailableView(
                    "暂无推荐歌曲",
                    systemImage: "music.note.list",
                    description: Text("当前音乐服务没有返回可显示的歌曲。")
                )
                .frame(maxWidth: .infinity, minHeight: 280)
                .padding(24)
            case .loaded:
                EmptyView()
            }
        }
    }
}

private struct HomeRecommendationHeroHeader: View {
    let title: String
    let subtitle: String
    let source: CatalogSource
    let artworkSeed: String
    let artworkURL: String?
    let tracks: [MusicTrackSnapshot]
    let playbackOrigin: HomeRecommendationPlaybackOrigin

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        CollectionDetailHeader(
            hasTracks: !tracks.isEmpty,
            play: { play(tracks) },
            shuffle: { play(tracks.shuffled()) }
        ) {
            ArtworkView(
                seed: artworkSeed,
                url: artworkURL,
                cornerRadius: 10,
                showsNote: false,
                targetSize: 900
            )
        } metadata: {
            VStack(alignment: .leading, spacing: 9) {
                Text(title)
                    .font(.largeTitle.weight(.bold))
                    .lineLimit(2)

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                HStack(spacing: 10) {
                    SourceBadge(source: source)

                    Text("\(tracks.count) 首")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .alert("无法播放推荐歌曲", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func play(_ snapshots: [MusicTrackSnapshot]) {
        guard !snapshots.isEmpty else { return }
        do {
            let queue = try snapshots.map {
                try CatalogSearchImporter.track(from: $0, in: modelContext)
            }
            guard let first = queue.first else { return }
            try modelContext.save()
            player.play(
                first,
                in: queue,
                context: modelContext,
                originRemotePlaylistID: remotePlaylistID,
                originTitle: title
            )
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }

    private var remotePlaylistID: String? {
        guard case .remotePlaylist(let id) = playbackOrigin else { return nil }
        return id
    }
}
