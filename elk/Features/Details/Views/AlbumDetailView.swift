import SwiftUI
import SwiftData

struct AlbumDetailView: View {
    let localID: UUID
    @Query private var albums: [Album]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme
    @State private var detailHeaderHeight: CGFloat = 0

    init(localID: UUID) {
        self.localID = localID
        let id = localID
        _albums = Query(filter: #Predicate<Album> { $0.localID == id })
    }

    var body: some View {
        if let album = albums.first {
            let tracks = album.orderedTracks
            let layout = PlaylistTrackLayout(content: .album, ownership: .local)
            List {
                CollectionDetailHeader(
                    hasTracks: !tracks.isEmpty,
                    play: { play(tracks, from: album) },
                    shuffle: { play(tracks.shuffled(), from: album) }
                ) {
                    ArtworkView(
                        seed: albumArtworkSeed(album),
                        url: album.pictureID,
                        cornerRadius: 10,
                        targetSize: 900
                    )
                } metadata: {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(album.name)
                            .font(.largeTitle.weight(.bold))
                            .lineLimit(2)

                        if let artist = album.artist {
                            NavigationLink(value: Route.artist(artist.localID)) {
                                Text(album.artistName)
                                    .font(.title3)
                                    .foregroundStyle(appTheme.accentText(in: colorScheme))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(album.artistName)
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 10) {
                            SourceBadge(source: album.source)

                            Text("\(tracks.count) 首")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            let details = [album.genreName, album.yearText]
                                .filter { !$0.isEmpty }
                                .joined(separator: " · ")
                            if !details.isEmpty {
                                Text(details)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    guard abs(newHeight - detailHeaderHeight) >= 1 else { return }
                    detailHeaderHeight = newHeight
                }
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                if !tracks.isEmpty {
                    PlaylistTrackColumnHeader(layout: layout)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                ForEach(Array(tracks.enumerated()), id: \.element.localID) { index, track in
                    TrackRow(
                        track: track,
                        index: index + 1,
                        playbackQueue: tracks,
                        playbackQueueTitle: album.name,
                        playlistLayout: layout
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .alignmentGuide(.listRowSeparatorLeading) { dimensions in
                        dimensions[.leading]
                            + PlaylistTrackColumnMetrics.separatorLeadingInset
                    }
                    .alignmentGuide(.listRowSeparatorTrailing) { dimensions in
                        dimensions[.trailing]
                            - PlaylistTrackColumnMetrics.separatorTrailingInset
                    }
                }

                if !tracks.isEmpty {
                    TrackCollectionSummary(
                        trackCount: tracks.count,
                        totalDuration: tracks.reduce(0) {
                            $0 + max(0, $1.duration)
                        }
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

                RelatedArtistsSection(
                    artists: RelatedArtistItem.localArtists(in: tracks)
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(RelatedArtistsSection.backgroundColor)
            }
            .listStyle(.plain)
            .contentMargins(.horizontal, 0, for: .scrollContent)
            .overlay {
                if tracks.isEmpty {
                    CenteredContentState(topInset: detailHeaderHeight) {
                        ContentUnavailableView(
                            "专辑为空",
                            systemImage: "music.note.list",
                            description: Text("这张专辑暂时没有歌曲。")
                        )
                    }
                    .allowsHitTesting(false)
                }
            }
            .navigationTitle(album.name)
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
        } else {
            ContentUnavailableView("找不到专辑", systemImage: "square.stack")
        }
    }

    private func play(_ tracks: [Track], from album: Album) {
        guard let first = tracks.first else { return }
        player.play(
            first,
            in: tracks,
            context: modelContext,
            originAlbum: album
        )
    }
}
