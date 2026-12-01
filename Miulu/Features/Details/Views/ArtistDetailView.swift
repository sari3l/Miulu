import SwiftUI
import SwiftData

struct ArtistDetailView: View {
    let localID: UUID
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    @Environment(\.modelContext) private var readContext
    private var artists: [LibraryArtistValue] {
        libraryRead.resolve(.artist, id: localID).flatMap { libraryRead.artistsByID[$0] }.map { [$0] } ?? []
    }
    @State private var presentation = LocalLibraryDetailPresentation()

    init(localID: UUID) {
        self.localID = localID
    }

    var body: some View {
        Group {
            if let artist = presentation.artist, artist.localID == artists.first?.localID {
                let artistTracks = presentation.tracks
                let artistAlbums = presentation.albums
                let songsDestination: Route = .artistSongs(artist.localID)
                let albumsDestination: Route = artist.source == .mock
                    ? .libraryAlbums
                    : .catalogAlbums(
                        CatalogQueryRoute(query: artist.name, source: artist.source)
                    )
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 30) {
                        ArtistHeroHeader(
                            name: artist.name,
                            artworkSeed: artistArtworkSeed(artist),
                            artworkURL: artist.artworkURL,
                            tracks: artistTracks,
                            remoteTracks: [],
                            artist: RelatedArtistItem.snapshot(artist)
                        )

                        if !artist.bio.isEmpty {
                            Text(MusicDisplayText.simplified(artist.bio))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 20)
                        }

                        LocalTopTracksSection(
                            title: "歌曲排行",
                            tracks: Array(artistTracks.prefix(24)),
                            destination: songsDestination
                        )

                        LocalAlbumGridSection(
                            title: "代表专辑",
                            albums: Array(artistAlbums.prefix(4)),
                            playbackQueues: presentation.albumQueues
                        )

                        Shelf(
                            title: "专辑",
                            items: artistAlbums,
                            minimumCardWidth: 180,
                            maximumVisibleCards: 5,
                            showsTitleChevron: true,
                            titleRoute: albumsDestination
                        ) { album in
                            LibraryPlayableAlbumCard(
                                album: album,
                                subtitle: album.yearText,
                                playbackQueue: presentation.albumQueues[album.localID]
                            )
                        }

                        LocalArtistCollaboratorsContent(artist: artist, tracks: artistTracks, snapshotID: presentation.snapshotID)
                    }
                }
#if os(macOS)
                .ignoresSafeArea(.container, edges: .top)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
#endif
                .musicDetailStyle(title: artist.name, artwork: artist.artworkURL)
                .toolbar {
#if os(macOS)
                    ToolbarSpacer(.flexible, placement: .principal).hidden()
#endif
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) {
                        CatalogFavoriteButton(target: .artist(MusicArtistSnapshot(source: artist.source, providerID: artist.providerID,
                            name: artist.name, artworkURL: artist.artworkURL)))
                    }
                }
#if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
#endif
            } else if artists.isEmpty {
                ContentUnavailableView("找不到艺人", systemImage: "music.mic")
            } else {
                ProgressView("正在载入艺人…")
            }
        }
        .task(id: artists.first.map { presentation.key(artistID: $0.localID, includesAlbums: true, context: readContext) }) {
            if let record = artists.first { await presentation.load(artistID: record.localID, includesAlbums: true, context: readContext) }
        }
    }
}

/// Local previews keep their own library ordering when expanded as well.
struct LocalArtistSongsView: View {
    let localID: UUID
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    @Environment(\.modelContext) private var readContext
    private var artists: [LibraryArtistValue] {
        libraryRead.resolve(.artist, id: localID).flatMap { libraryRead.artistsByID[$0] }.map { [$0] } ?? []
    }
    @State private var presentation = LocalLibraryDetailPresentation()

    init(localID: UUID) {
        self.localID = localID
    }

    var body: some View {
        Group {
            if let artist = presentation.artist, artist.localID == artists.first?.localID {
                let tracks = presentation.tracks
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(tracks) { track in
                            TrackRow(track: track, playbackQueue: tracks, playbackQueueTitle: "\(artist.name)的歌曲排行")
                            Divider()
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 40)
                }
            } else if artists.isEmpty {
                ContentUnavailableView("找不到艺人", systemImage: "music.mic")
            } else {
                ProgressView("正在载入歌曲…")
            }
        }
        .task(id: artists.first.map { presentation.key(artistID: $0.localID, includesAlbums: false, context: readContext) }) {
            if let record = artists.first { await presentation.load(artistID: record.localID, includesAlbums: false, context: readContext) }
        }
        .navigationTitle("歌曲排行")
    }
}

/// Derive collaboration inputs once per committed detail snapshot. Building
/// them in body repeatedly decoded every song's provider and artist metadata.
private struct LocalArtistCollaboratorsContent: View {
    let artist: Artist
    let tracks: [Track]
    let snapshotID: UUID
    @Environment(\.modelContext) private var context
    @State private var derived = LocalTrackDerivedPresentation()

    var body: some View {
        Group {
            if derived.isCurrent(snapshotID: snapshotID, context: context) {
                if artist.source == .mock {
                    RelatedArtistsSection(title: "合作艺人", artists: derived.artists)
                        .background(RelatedArtistsSection.backgroundColor)
                } else {
                    CatalogArtistCollaboratorsSection(artist: RelatedArtistItem.snapshot(artist), seedTracks: derived.seeds)
                        .id(snapshotID)
                }
            } else {
                ProgressView("正在载入合作艺人…").padding(20)
            }
        }
        .task(id: derived.key(snapshotID: snapshotID, context: context)) {
            await derived.load(tracks, snapshotID: snapshotID, context: context,
                includesSeeds: artist.source != .mock, excluding: RelatedArtistItem.snapshot(artist))
        }
    }
}
