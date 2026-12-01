#if os(iOS)
import SwiftUI
import SwiftData
import Observation

@MainActor @Observable
final class PlaylistSuggestionsState {
    private(set) var tracks: [Track] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private var candidates: [Track] = []
    private var generation = UUID()

    func load(snapshot: LibraryReadSnapshot, session: PlaylistAddSession, accounts: MusicAccountStore,
              discovery: MusicDiscoveryStore, sources: [CatalogSource], limit: Int = 5) async {
        let token = UUID(); generation = token
        isLoading = true
        errorMessage = nil
        let recent = snapshot.recentEntries.prefix(60).compactMap { $0.resolvedTrack(in: snapshot) }
        candidates = recent
        choose(snapshot: snapshot, session: session, refreshing: false, limit: limit)
        defer { if generation == token { isLoading = false } }
        var recommendations: [Track] = []
        for source in sources {
            guard !Task.isCancelled else { return }
            if accounts.account(for: source) != nil {
                do {
                    let feed = try await accounts.homeRecommendations(for: source)
                    guard !Task.isCancelled, generation == token else { return }
                    recommendations += feed.tracks.map(CatalogSearchImporter.transientTrack)
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled, generation == token else { return }
                    errorMessage = "部分渠道暂时无法提供建议歌曲。"
                }
            }
            if discovery.sources.contains(source) {
                let request = MusicDiscoveryRequest(source: source, kind: .newReleases)
                await discovery.load(request)
                guard !Task.isCancelled, generation == token else { return }
                let state = discovery.state(for: request)
                recommendations += state.feed.tracks.map(CatalogSearchImporter.transientTrack)
                if state.errorMessage != nil { errorMessage = "部分渠道暂时无法提供建议歌曲。" }
            }
        }
        guard !Task.isCancelled, generation == token else { return }
        // Three recent listens then two channel suggestions, followed by a
        // reserve pool for refreshes. Existing playlist entries are excluded.
        candidates = Array(recent.prefix(3)) + Array(recommendations.prefix(2))
            + Array(recent.dropFirst(3)) + Array(recommendations.dropFirst(2))
        choose(snapshot: snapshot, session: session, refreshing: false, limit: limit)
    }

    func choose(snapshot: LibraryReadSnapshot, session: PlaylistAddSession, refreshing: Bool, limit: Int = 5) {
        let previous = Set(tracks.map(\.sourceIdentity))
        var seen = Set<String>()
        var available = candidates.filter { track in
            guard session.playlist.accepts(track), !session.contains(track, in: snapshot) else { return false }
            let references = Set(track.providerReferences.map(\.searchID))
            let key = track.canonicalID?.uuidString ?? track.sourceIdentity
            guard !seen.contains(key), seen.isDisjoint(with: references) else { return false }
            seen.insert(key); seen.formUnion(references)
            return true
        }
        if refreshing {
            available = available.filter { !previous.contains($0.sourceIdentity) }.shuffled()
                + available.filter { previous.contains($0.sourceIdentity) }.shuffled()
        }
        tracks = Array(available.prefix(limit))
    }
}

struct PlaylistSuggestionsView: View {
    enum Presentation {
        case playlistCard
        case searchSection
    }

    let session: PlaylistAddSession
    var presentation: Presentation = .playlistCard
    @LibraryRead private var snapshot: LibraryReadSnapshot
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(MusicDiscoveryStore.self) private var discovery
    @Environment(SearchState.self) private var search
    @State private var state = PlaylistSuggestionsState()
    @State private var retry = 0

    private var request: String {
        search.activeSources.map { "\($0.rawValue):\(SearchState.playlistContextID(for: $0, accounts: accounts))" }.joined()
            + session.playlist.localID.uuidString + "-\(retry)"
    }

    private var suggestionLimit: Int { presentation == .searchSection ? 12 : 5 }

    var body: some View {
        Group {
            switch presentation {
            case .playlistCard: playlistCard
            case .searchSection: searchSection
            }
        }
        .task(id: request) {
            await state.load(snapshot: snapshot, session: session, accounts: accounts,
                             discovery: discovery, sources: search.activeSources, limit: suggestionLimit)
        }
        .onChange(of: snapshot.playlistsByID[session.playlist.localID]?.entryIDs) {
            state.choose(snapshot: snapshot, session: session, refreshing: false, limit: suggestionLimit)
        }
    }

    private var playlistCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("建议歌曲").font(.title3.bold())
                    Text("最近听过与渠道推荐，试听后直接添加")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                refreshButton
            }
            ForEach(state.tracks) { track in PlaylistAddTrackRow(track: track, session: session) }
            emptyState
        }
        .padding(16)
        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 16))
    }

    /// Search uses four-song columns like the other horizontally browsed sections.
    /// The playlist detail keeps its separate, compact five-song card above.
    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("建议歌曲").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                refreshButton
            }
            if !state.tracks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(Array(stride(from: 0, to: state.tracks.count, by: 4)), id: \.self) { start in
                            let tracks = Array(state.tracks.dropFirst(start).prefix(4))
                            VStack(spacing: 0) {
                                ForEach(tracks) { track in
                                    PlaylistAddTrackRow(track: track, session: session)
                                        .padding(.vertical, 4)
                                    if track.id != tracks.last?.id {
                                        Divider().padding(.leading, 64)
                                    }
                                }
                            }
                            .containerRelativeFrame(.horizontal) { width, _ in
                                min(max(width - 28, 0), 440)
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .accessibilityIdentifier("playlist-search-suggestions")
            }
            emptyState
        }
    }

    private var refreshButton: some View {
        Button {
            if state.tracks.isEmpty { retry += 1 }
            else { state.choose(snapshot: snapshot, session: session, refreshing: true, limit: suggestionLimit) }
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 17, weight: .regular)).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .disabled(state.isLoading || session.isSaving)
        .accessibilityLabel("换一批建议歌曲")
    }

    @ViewBuilder private var emptyState: some View {
        if state.tracks.isEmpty {
            if state.isLoading { ProgressView("正在查找建议歌曲…").padding(.vertical, 16) }
            else {
                Text(state.errorMessage ?? "暂时没有更多建议歌曲。可以从渠道或资料库添加音乐。")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12)
            }
        }
    }
}
#endif
