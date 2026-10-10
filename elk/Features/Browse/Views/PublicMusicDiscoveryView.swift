import SwiftUI

/// Discovery owns release / popularity feeds; iOS Home composes its own themed shelves.
struct PublicMusicDiscoveryView: View {
    var sections: [MusicDiscoveryFeedKind] = [.newReleases, .newAlbums, .playlists]
    var playlistTitle = "热门歌单"
    var playlistLimit = 12
    @Environment(MusicDiscoveryStore.self) private var discovery

    private var requests: [MusicDiscoveryRequest] {
        sections.flatMap { kind in
            discovery.sources(for: kind).map { MusicDiscoveryRequest(source: $0, kind: kind) }
        }
    }

    var body: some View {
        shelves
            .catalogLibraryMetadata()
            .task(id: requests) {
                await withTaskGroup(of: Void.self) { group in
                    for request in requests { group.addTask { await discovery.load(request) } }
                }
            }
    }

    private var shelves: some View {
        VStack(alignment: .leading, spacing: 30) { feedSections }
    }

    private var feedSections: some View {
        ForEach(sections, id: \.self) { kind in
            if !discovery.sources(for: kind).isEmpty {
                DiscoveryFeedSection(kind: kind, playlistTitle: playlistTitle, playlistLimit: playlistLimit)
            }
        }
    }
}

/// Each shelf observes its own feed, so a different source/theme finishing
/// does not rebuild this screen's parent or unrelated shelves.
private struct DiscoveryFeedSection: View {
    let kind: MusicDiscoveryFeedKind
    let playlistTitle: String
    let playlistLimit: Int
    @Environment(MusicDiscoveryStore.self) private var discovery

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind == .playlists ? playlistTitle : kind.title)
                .font(.title2.bold())
                .padding(.horizontal, 20)
            feedStatus(for: kind)
            switch kind {
            case .playlists:
                playlistShelf
            case .newReleases:
                let tracks = interleaved(discovery.sources.map {
                    discovery.state(for: MusicDiscoveryRequest(source: $0, kind: kind)).feed.tracks
                })
                if !tracks.isEmpty { DiscoveryTrackShelf(tracks: tracks) }
            case .newAlbums:
                albumShelf
            }
        }
    }

    private var playlistShelf: some View {
        let playlists = Array(interleaved(discovery.sources.map {
            discovery.state(for: MusicDiscoveryRequest(source: $0, kind: .playlists)).feed.playlists
        }).prefix(playlistLimit))
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(playlists) { playlist in
                    MusicArtworkNavigationLink(value: Route.searchPlaylist(playlist), matchesArtworkOnly: true) {
                        VStack(alignment: .leading, spacing: 8) {
                            GeometryReader { geometry in
                                ArtworkView(seed: playlist.id, url: playlist.artworkURL, cornerRadius: 14,
                                            showsNote: false, targetSize: max(geometry.size.width, geometry.size.height))
                            }
                                .aspectRatio(1, contentMode: .fit)
                                .musicArtworkSource()
                            Text(MusicDisplayText.simplified(playlist.title))
                                .font(.headline).lineLimit(2, reservesSpace: true)
                            Text(playlist.source.displayName)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                    .containerRelativeFrame(.horizontal) { width, _ in min(300, max(200, width * 0.62)) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }

    private var albumShelf: some View {
        let albums = interleaved(discovery.albumSources.map {
            discovery.state(for: MusicDiscoveryRequest(source: $0, kind: .newAlbums)).feed.albums
        })
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(albums) { album in
                    MusicArtworkNavigationLink(value: Route.catalogAlbum(album), matchesArtworkOnly: true) {
                        VStack(alignment: .leading, spacing: 6) {
                            GeometryReader { geometry in
                                ArtworkView(seed: album.providerID, url: album.artworkURL, cornerRadius: 10,
                                            showsNote: false, targetSize: max(geometry.size.width, geometry.size.height))
                            }
                                .aspectRatio(1, contentMode: .fit)
                                .musicArtworkSource()
                            Text(MusicDisplayText.simplified(album.title)).font(.headline).lineLimit(1)
                            Text(MusicDisplayText.simplified(album.artistNames.joined(separator: " / ")))
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                    .containerRelativeFrame(.horizontal) { width, _ in min(220, max(150, (width - 56) / 2)) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }

    @ViewBuilder
    private func feedStatus(for kind: MusicDiscoveryFeedKind) -> some View {
        switch discovery.sectionStatus(for: kind) {
        case .content:
            EmptyView()
        case .loading:
            ProgressView("正在加载…")
                .font(.subheadline).padding(.horizontal, 20).padding(.vertical, 16)
        case .unavailable:
            HStack(alignment: .top, spacing: 12) {
                Text("暂时无法加载，请稍后重试")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("重试") {
                    Task {
                        await withTaskGroup(of: Void.self) { group in
                            for source in discovery.sources(for: kind) {
                                group.addTask {
                                    await discovery.load(.init(source: source, kind: kind), forceRefresh: true)
                                }
                            }
                        }
                    }
                }
                .accessibilityLabel("重试\(kind.title)")
            }
            .padding(.horizontal, 20)
        case .empty:
            Text("暂未提供内容")
                .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 20)
        }
    }

    private func interleaved<Item>(_ groups: [[Item]]) -> [Item] {
        (0..<(groups.map(\.count).max() ?? 0)).flatMap { index in
            groups.compactMap { index < $0.count ? $0[index] : nil }
        }
    }
}

private struct DiscoveryTrackShelf: View {
    let tracks: [MusicTrackSnapshot]
    private struct Column: Identifiable {
        let id: String
        let tracks: [MusicTrackSnapshot]
    }
    private var columns: [Column] {
        stride(from: 0, to: tracks.count, by: 4).map {
            Column(id: tracks[$0].id, tracks: Array(tracks[$0..<min($0 + 4, tracks.count)]))
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 20) {
                ForEach(columns) { column in
                    VStack(spacing: 0) {
                        ForEach(column.tracks) { track in
                            RemoteTrackRow(result: track, playbackQueue: tracks, playbackQueueTitle: "新歌精选",
                                           presentation: rowPresentation, showsBottomSeparator: true,
                                           recordsSearchHistory: false)
                        }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in min(440, max(280, width - 60)) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }

    private var rowPresentation: TrackRowPresentation {
#if os(iOS)
        .standard
#else
        .compact
#endif
    }
}
