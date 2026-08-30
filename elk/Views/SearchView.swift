import SwiftData
import SwiftUI

struct SearchView: View {
    @Environment(SearchState.self) private var search

    var body: some View {
        @Bindable var search = search

        ScrollView {
            if let source = search.activeSource {
                if query.isEmpty {
                    SourceSearchPrompt(
                        source: source
                    )
                } else {
                    SearchResultsContent(
                        query: query,
                        source: source,
                        remoteResults: search.remoteResults,
                        isLoading: search.isLoading
                    )
                }
            }
        }
        .navigationTitle("搜索")
#if !os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            if search.showsSourceSwitcher {
                HStack {
                    Spacer(minLength: 0)
                    SearchSourceSwitcher(
                        selection: $search.selectedSource,
                        sources: search.availableSources
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
#endif
        .task(id: search.request) {
            await search.refreshRemoteResults()
        }
    }

    private var query: String {
        search.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

}

struct SearchSourceSwitcher: View {
    @Binding var selection: CatalogSource?
    let sources: [CatalogSource]

    var body: some View {
        Picker("音乐来源", selection: $selection) {
            ForEach(sources) { source in
                Text(source.displayName)
                    .tag(source as CatalogSource?)
            }
        }
        .pickerStyle(.palette)
        .labelsHidden()
        .accessibilityLabel("搜索音乐来源")
        .glassEffect()
    }
}

private struct SourceSearchPrompt: View {
    let source: CatalogSource

    var body: some View {
        ContentUnavailableView(
            "搜索\(source.displayName)",
            systemImage: source.systemImage,
            description: Text("在搜索框中输入歌曲、艺人或歌词关键词")
        )
        .frame(maxWidth: .infinity, minHeight: 360)
    }
}

private struct SearchResultsContent: View {
    let query: String
    let source: CatalogSource
    let remoteResults: [SourceSearchResult]
    let isLoading: Bool

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 24) {
            if isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在搜索\(source.displayName)…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            ForEach(remoteResults) { result in
                RemoteSourceResults(result: result)
            }

            if showsEmptyState {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, minHeight: 280)
            }

            Text("搜索与播放由当前所选音乐服务提供")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 8)
        }
        .padding(20)
    }

    private var showsEmptyState: Bool {
        guard !isLoading else { return false }
        return remoteResults.isEmpty
            || remoteResults.allSatisfy { $0.tracks.isEmpty && $0.errorMessage == nil }
    }
}

private struct RemoteSourceResults: View {
    let result: SourceSearchResult

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let errorMessage = result.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else if result.tracks.isEmpty {
                Text("没有找到歌曲")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                ForEach(result.tracks) { track in
                    RemoteTrackRow(result: track)
                    Divider()
                }
            }
        }
        .task(id: artworkPrefetchID) {
            if !artworkPrefetchRequests.isEmpty {
                await PyncmdArtworkCache.shared.prefetch(
                    artworkPrefetchRequests,
                    maxConcurrent: 3
                )
            } else if !remoteArtworkPrefetchURLs.isEmpty {
                await RemoteArtworkCache.shared.prefetch(
                    remoteArtworkPrefetchURLs,
                    maxConcurrent: 3
                )
            }
        }
    }

    private var artworkPrefetchID: [String] {
        result.tracks.compactMap(\.artworkReference)
    }

    private var artworkPrefetchRequests: [PyncmdArtworkRequest] {
        guard result.source == .joox else { return [] }

        var seen = Set<String>()
        return result.tracks.compactMap { track in
            guard let reference = track.artworkReference,
                  let request = PyncmdArtworkRequest(reference: reference),
                  seen.insert(reference).inserted
            else {
                return nil
            }
            return request
        }
    }

    private var remoteArtworkPrefetchURLs: [URL] {
        guard result.source != .joox else { return [] }
        var seen = Set<URL>()
        return result.tracks.compactMap { track in
            guard let reference = track.artworkReference,
                  let url = URL(string: reference),
                  seen.insert(url).inserted
            else { return nil }
            return url
        }
    }
}

private struct RemoteTrackRow: View {
    let result: MusicTrackSnapshot

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Query private var importedTracks: [Track]
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var isShowingError = false
    @State private var errorMessage = ""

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
            accessibilitySourceName: result.source.displayName,
            play: play,
            toggleFavorite: toggleFavorite
        )
        .contextMenu { contextMenu }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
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
