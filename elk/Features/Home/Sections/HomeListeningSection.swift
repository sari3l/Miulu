import SwiftData
import SwiftUI

/// A local listening mix is available without provider login; never label a
/// public new-release feed as an account's personalized recommendation.
struct HomeListeningSection: View {
    let libraryTracks: [Track]
    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(MusicDiscoveryStore.self) private var discovery
    @Environment(\.modelContext) private var context
    @Query private var recentEntries: [PlaylistEntry]
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var playTask: Task<Void, Never>?

    init(libraryTracks: [Track]) {
        self.libraryTracks = libraryTracks
        let predicate = #Predicate<PlaylistEntry> { $0.playlist?.kindRaw == "recentlyPlayed" }
        _recentEntries = Query(filter: predicate)
    }

    private var queue: [Track] {
        let recent = recentEntries.sorted {
            ($0.lastPlayedAt ?? $0.addedAt) > ($1.lastPlayedAt ?? $1.addedAt)
        }.prefix(60).compactMap(\.resolvedTrack)
        return HomeListeningQueue.tracks(recent: recent, library: libraryTracks)
    }

    private var starterPlaylists: [MusicPlaylistSnapshot] {
        discovery.sources.flatMap {
            discovery.state(for: MusicDiscoveryRequest(source: $0, kind: .playlists)).feed.playlists
        }
    }

    private var title: String { queue.isEmpty ? "随心听" : "专属电台" }
    private var subtitle: String {
        queue.isEmpty ? "从精选歌单开始，遇见喜欢的音乐" : "从最近播放与收藏中，随机重逢好音乐"
    }
    private var artwork: String? { queue.first?.coverURL ?? starterPlaylists.first?.artworkURL }

    var body: some View {
        Button(action: startListening) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [Color(red: 0.14, green: 0.23, blue: 0.28),
                                        Color(red: 0.07, green: 0.10, blue: 0.16)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let artwork {
                    ArtworkView(seed: "home-station", url: artwork, cornerRadius: 0, showsNote: false, targetSize: 700)
                        .overlay(.black.opacity(0.32))
                        .overlay(LinearGradient(colors: [.clear, .black.opacity(0.75)],
                                                startPoint: .top, endPoint: .bottom))
                } else {
                    Image("ELKSymbol").resizable().scaledToFit()
                        .frame(width: 110, height: 110).opacity(0.3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(24)
                }
                VStack(alignment: .leading, spacing: 9) {
                    Label("为你播放", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.85))
                    Spacer(minLength: 20)
                    HStack(alignment: .bottom, spacing: 20) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(title).font(.title.bold())
                            Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                        }
                        Spacer(minLength: 0)
                        ZStack {
                            Circle().fill(.white).frame(width: 48, height: 48)
                            if isLoading { ProgressView().tint(.black) }
                            else { Image(systemName: "play.fill").font(.title3).foregroundStyle(.black).offset(x: 1) }
                        }
                    }
                }
                .padding(22)
            }
            .frame(height: 220)
            .clipShape(.rect(cornerRadius: 20))
            .foregroundStyle(.white)
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .disabled(isLoading || (queue.isEmpty && starterPlaylists.isEmpty))
        .accessibilityLabel("播放\(title)，\(subtitle)")
        .padding(.horizontal, 20)
        .task(id: queue.isEmpty) {
            guard queue.isEmpty else { return }
            await withTaskGroup(of: Void.self) { group in
                for source in discovery.sources {
                    group.addTask { await discovery.load(MusicDiscoveryRequest(source: source, kind: .playlists)) }
                }
            }
        }
        .onDisappear { playTask?.cancel(); playTask = nil }
        .alert("暂时无法开始播放", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func startListening() {
        let mix = queue.shuffled()
        if let first = mix.first {
            player.play(first, in: mix, context: context, originTitle: "专属电台")
            return
        }
        guard let playlist = starterPlaylists.randomElement() else { return }
        isLoading = true
        playTask = Task { @MainActor in
            defer { isLoading = false }
            do {
                let tracks = try await search.publicPlaylistTracks(for: playlist).shuffled()
                try Task.checkCancellation()
                guard let first = tracks.first else { throw MusicServiceError.streamUnavailable }
                player.playCatalog(first, in: tracks, context: context,
                                   originRemotePlaylistID: playlist.id, originTitle: "随心听")
            } catch is CancellationError {
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
