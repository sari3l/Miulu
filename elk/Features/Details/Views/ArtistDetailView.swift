import SwiftUI
import SwiftData

struct ArtistDetailView: View {
    let localID: UUID
    @Query private var artists: [LocalArtistRecord]

    init(localID: UUID) {
        self.localID = localID
        let id = localID
        _artists = Query(filter: #Predicate<LocalArtistRecord> { $0.localID == id })
    }

    var body: some View {
        if let artist = artists.first?.projection(includeContent: true) {
            let artistTracks = artistRankingTracks(artist)
            let artistAlbums = artist.albums.sorted {
                let leftDate = $0.releaseDate ?? .distantPast
                let rightDate = $1.releaseDate ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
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
                        albums: Array(artistAlbums.prefix(4))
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
                            subtitle: album.yearText
                        )
                    }

                    if artist.source == .mock {
                        RelatedArtistsSection(
                            title: "合作艺人",
                            artists: RelatedArtistItem.localArtists(in: artistTracks)
                                .filter { !$0.artist.matches(RelatedArtistItem.snapshot(artist)) }
                        )
                        .background(RelatedArtistsSection.backgroundColor)
                    } else {
                        CatalogArtistCollaboratorsSection(
                            artist: RelatedArtistItem.snapshot(artist),
                            seedTracks: artistTracks.map { track in
                                var snapshot = UnifiedRecordingStore.snapshot(track)
                                snapshot.artistSnapshots = track.artists.map { RelatedArtistItem.snapshot($0) }
                                return snapshot
                            }
                        )
                    }
                }
            }
#if os(macOS)
            .ignoresSafeArea(.container, edges: .top)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
#endif
            .musicDetailStyle(title: artist.name, artwork: artist.artworkURL)
            .toolbar {
#if os(macOS)
                ToolbarSpacer(.flexible, placement: .principal)
                    .hidden()
#endif
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    CatalogFavoriteButton(target: .artist(MusicArtistSnapshot(source: artist.source, providerID: artist.providerID, name: artist.name, artworkURL: artist.artworkURL)))
                }
            }
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
        } else {
            ContentUnavailableView("找不到艺人", systemImage: "music.mic")
        }
    }
}

/// Local previews keep their own library ordering when expanded as well.
struct LocalArtistSongsView: View {
    let localID: UUID
    @Query private var artists: [LocalArtistRecord]

    init(localID: UUID) {
        self.localID = localID
        let id = localID
        _artists = Query(filter: #Predicate<LocalArtistRecord> { $0.localID == id })
    }

    var body: some View {
        Group {
            if let artist = artists.first?.projection(includeContent: true) {
                let tracks = artistRankingTracks(artist)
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
            } else {
                ContentUnavailableView("找不到艺人", systemImage: "music.mic")
            }
        }
        .navigationTitle("歌曲排行")
    }
}

private func artistRankingTracks(_ artist: Artist) -> [Track] {
    artist.tracks.sorted {
        if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
        return $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
}
