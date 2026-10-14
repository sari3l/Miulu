#if os(iOS)
import SwiftUI
import Observation

@MainActor @Observable
final class PlaylistChannelSearch {
    private(set) var tracks: [Track] = []
    private(set) var albums: [MusicAlbumSnapshot] = []
    private(set) var isLoading = false
    private(set) var errors: [String] = []
    private(set) var hasMore = false
    private var nextPage = 1
    private var generation = UUID()

    func load(query: String, sources: [CatalogSource], search: SearchState, more: Bool = false) async {
        let token = UUID(); generation = token
        if !more { tracks = []; albums = []; errors = []; nextPage = 1; hasMore = false }
        guard !query.isEmpty, !sources.isEmpty else { isLoading = false; return }
        isLoading = true
        defer { if generation == token { isLoading = false } }
        if !more {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        }
        let page = nextPage
        let results = await withTaskGroup(of: SourceSearchResult?.self) { group in
            for source in sources {
                group.addTask { await search.page(for: .init(query: query, source: source), number: page, limit: 30) }
            }
            var results: [SourceSearchResult] = []
            for await result in group { if let result { results.append(result) } }
            return results.sorted { (sources.firstIndex(of: $0.source) ?? 0) < (sources.firstIndex(of: $1.source) ?? 0) }
        }
        guard !Task.isCancelled, generation == token else { return }
        var trackIDs = Set(tracks.map(\.sourceIdentity))
        tracks += results.flatMap(\.tracks).map(CatalogSearchImporter.transientTrack).filter { trackIDs.insert($0.sourceIdentity).inserted }
        var albumIDs = Set(albums.map(\.id))
        albums += results.flatMap(\.albums).filter { albumIDs.insert($0.id).inserted }
        errors = results.compactMap { result in result.errorMessage.map { "\(result.source.displayName)：\($0)" } }
        hasMore = results.contains { $0.hasMore || $0.albumHasMore }
        nextPage = page + 1
    }
}

struct PlaylistChannelBrowser: View {
    let query: String
    let session: PlaylistAddSession
    @Environment(SearchState.self) private var search
    @Environment(MusicDiscoveryStore.self) private var discovery
    @State private var selection: CatalogSource?
    @State private var results = PlaylistChannelSearch()
    @State private var retry = 0
    @State private var moreTask: Task<Void, Never>?
    @State private var category = Category.songs

    private enum Category: String, CaseIterable, Identifiable {
        case songs = "歌曲", albums = "专辑", playlists = "播放列表"
        var id: Self { self }
    }

    private var sources: [CatalogSource] {
        search.activeSources.filter { source in
            (selection == nil || source == selection) && (session.playlist.acceptsMixedSources || source == session.playlist.source)
        }
    }
    private var request: SearchRequest { .init(query: query, sources: sources) }
    private var playlists: [MusicPlaylistSnapshot] {
        sources.flatMap { discovery.state(for: .init(source: $0, kind: .playlists)).feed.playlists }
            .filter { query.isEmpty || $0.title.localizedStandardContains(query) || $0.subtitle.localizedStandardContains(query) }
    }
    private var hasCategoryResults: Bool {
        switch category {
        case .songs: !results.tracks.isEmpty
        case .albums: !results.albums.isEmpty
        case .playlists: !playlists.isEmpty
        }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Picker("音乐渠道", selection: $selection) {
                Text("所有已开启渠道").tag(Optional<CatalogSource>.none)
                ForEach(search.activeSources) { source in Text(source.displayName).tag(Optional(source)) }
            }
            .pickerStyle(.menu)
            if sources.isEmpty {
                ContentUnavailableView("没有可用渠道", systemImage: "music.note",
                                       description: Text("请开启音乐来源，或从资料库添加。"))
            } else if query.isEmpty {
                PlaylistSuggestionsView(session: session, presentation: .searchSection)
                channelPlaylists
            } else {
                Picker("渠道结果分类", selection: $category) {
                    ForEach(Category.allCases) { item in Text(item.rawValue).tag(item) }
                }
                .pickerStyle(.segmented)
                if results.isLoading { ProgressView("正在搜索…") }
                if category == .songs {
                    ForEach(results.tracks) { track in PlaylistAddTrackRow(track: track, session: session) }
                }
                if category == .albums {
                    ForEach(results.albums) { album in
                        NavigationLink {
                            PlaylistCollectionPicker(collection: .album(album), session: session)
                        } label: {
                            MusicPickerLabel(title: album.title, subtitle: album.artistNames.joined(separator: " / "),
                                             artwork: album.artworkURL, seed: album.providerID, showsDisclosure: true)
                        }
                        .padding(.vertical, 6)
                    }
                }
                if category == .playlists { channelPlaylists }
                if results.hasMore && category != .playlists {
                    Button("载入更多") {
                        moreTask = Task { await results.load(query: query, sources: sources, search: search, more: true) }
                    }
                    .disabled(results.isLoading)
                }
                if !results.errors.isEmpty {
                    Text(results.errors.joined(separator: "\n")).font(.footnote).foregroundStyle(.secondary)
                    Button("重试搜索") { retry += 1 }
                } else if !results.isLoading && !hasCategoryResults {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .buttonStyle(.plain)
        .task(id: request) {
            moreTask?.cancel()
            await results.load(query: query, sources: sources, search: search)
        }
        .task(id: retry) {
            guard retry > 0 else { return }
            await results.load(query: query, sources: sources, search: search)
        }
        .task(id: sources) {
            for source in sources where discovery.sources.contains(source) {
                await discovery.load(.init(source: source, kind: .playlists))
                guard !Task.isCancelled else { return }
            }
        }
        .onDisappear { moreTask?.cancel() }
    }

    @ViewBuilder private var channelPlaylists: some View {
        if !playlists.isEmpty {
            Text(query.isEmpty ? "渠道精选歌单" : "精选歌单中的匹配结果").font(.title3.bold()).padding(.top, 16)
            ForEach(playlists) { playlist in
                NavigationLink {
                    PlaylistCollectionPicker(collection: .playlist(playlist), session: session)
                } label: {
                    MusicPickerLabel(title: playlist.title, subtitle: "\(playlist.source.displayName) · \(playlist.subtitle)",
                                     artwork: playlist.artworkURL, seed: playlist.id, showsDisclosure: true)
                }
                .padding(.vertical, 6)
            }
        }
    }
}
#endif
