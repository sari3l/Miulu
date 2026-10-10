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
        "\(playlist.id):\(isPublicCatalog):\(accountContextID):\(retryRevision)"
    }

    private var accountContextID: String {
        SearchState.playlistContextID(for: playlist.source, accounts: accounts)
    }

    private func retry() {
        retryRevision += 1
    }

    private func loadTracks() async {
        phase = .loading
        tracks = []
        let contextID = accountContextID
        let requestedPlaylist = playlist
        let accountStore = accounts
        do {
            let loadedTracks: [MusicTrackSnapshot]
            if isPublicCatalog {
                loadedTracks = try await search.publicPlaylistTracks(for: playlist, contextID: contextID,
                                                                      forceRefresh: retryRevision > 0)
            } else {
                loadedTracks = try await search.cachedPlaylistTracks(for: playlist, contextID: contextID,
                                                                      forceRefresh: retryRevision > 0) {
                    try await accountStore.playlistTracks(for: requestedPlaylist)
                }
            }
            try Task.checkCancellation()
            guard contextID == accountContextID else { throw CancellationError() }
            tracks = loadedTracks
            phase = tracks.isEmpty ? .empty : .loaded
        } catch is CancellationError {
            guard !Task.isCancelled, contextID == accountContextID else { return }
            tracks = []
            phase = .failed("登录状态已发生变化，请重试加载。")
        } catch {
            guard !Task.isCancelled, contextID == accountContextID else { return }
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
        let layout = PlaylistTrackLayout(content: .regular)

        List {
            HomeRecommendationHeroHeader(
                title: title,
                subtitle: subtitle,
                artworkSeed: artworkSeed,
                artworkURL: artworkURL,
                tracks: tracks,
                playbackOrigin: playbackOrigin
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

#if !os(iOS)
            if !tracks.isEmpty {
                PlaylistTrackColumnHeader(layout: layout)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
#endif

            ForEach(tracks) { track in
#if os(iOS)
                RemoteTrackRow(
                    result: track,
                    playbackQueue: tracks,
                    playbackQueueTitle: title,
                    originRemotePlaylistID: playbackOrigin.remotePlaylistID,
                    recordsSearchHistory: false
                )
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(Color.clear)
#else
                CatalogAlbumTrackRow(
                    track: track,
                    playbackQueue: tracks,
                    playbackQueueTitle: title,
                    layout: layout,
                    originRemotePlaylistID: playbackOrigin.remotePlaylistID
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
#endif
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
        .catalogLibraryMetadata()
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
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
                        content: .regular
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
    let artworkSeed: String
    let artworkURL: String?
    let tracks: [MusicTrackSnapshot]
    let playbackOrigin: HomeRecommendationPlaybackOrigin

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        Group {
#if os(iOS)
            VStack(spacing: 18) {
                ArtworkView(seed: artworkSeed, url: artworkURL, cornerRadius: 12,
                            showsNote: false, targetSize: 600)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 280)
                VStack(spacing: 6) {
                    Text(MusicDisplayText.simplified(title))
                        .font(.title2.bold())
                    if !subtitle.isEmpty {
                        Text(MusicDisplayText.simplified(subtitle))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if !tracks.isEmpty {
                        Text("\(tracks.count) 首")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                PlayShuffleButtons(play: { play(tracks) }, shuffle: { play(tracks.shuffled()) })
                    .disabled(tracks.isEmpty)
            }
            .frame(maxWidth: .infinity)
            .padding(20)
#else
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
                Text(MusicDisplayText.simplified(title))
                    .font(.largeTitle.weight(.bold))
                    .lineLimit(2)

                if !subtitle.isEmpty {
                    Text(MusicDisplayText.simplified(subtitle))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                HStack(spacing: 10) {
                    Text("\(tracks.count) 首")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
#endif
        }
        .alert("无法播放推荐歌曲", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func play(_ snapshots: [MusicTrackSnapshot]) {
        guard !snapshots.isEmpty else { return }
        player.playCatalog(snapshots[0], in: snapshots, context: modelContext,
                           originRemotePlaylistID: remotePlaylistID, originTitle: title)
    }

    private var remotePlaylistID: String? {
        guard case .remotePlaylist(let id) = playbackOrigin else { return nil }
        return id
    }
}
