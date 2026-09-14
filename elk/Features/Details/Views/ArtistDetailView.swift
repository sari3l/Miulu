import SwiftUI
import SwiftData

struct ArtistDetailView: View {
    let localID: UUID
    @Query private var artists: [Artist]

    init(localID: UUID) {
        self.localID = localID
        let id = localID
        _artists = Query(filter: #Predicate<Artist> { $0.localID == id })
    }

    var body: some View {
        if let artist = artists.first {
            let artistTracks = artist.tracks.sorted {
                if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            let artistAlbums = artist.albums.sorted {
                let leftDate = $0.releaseDate ?? .distantPast
                let rightDate = $1.releaseDate ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            let songsDestination: Route = artist.source == .mock
                ? .librarySongs
                : .catalogSongs(
                    CatalogQueryRoute(query: artist.name, source: artist.source)
                )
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
                        sourceName: artist.source == .mock ? nil : artist.source.displayName,
                        tracks: artistTracks,
                        remoteTracks: []
                    )

                    if !artist.bio.isEmpty {
                        Text(artist.bio)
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

                    RelatedArtistsSection(
                        title: "合作艺人",
                        artists: RelatedArtistItem.localArtists(in: artistTracks)
                            .filter {
                                $0.name.compare(
                                    artist.name,
                                    options: [.caseInsensitive, .diacriticInsensitive]
                                ) != .orderedSame
                            }
                    )
                    .background(RelatedArtistsSection.backgroundColor)
                }
            }
#if os(macOS)
            .ignoresSafeArea(.container, edges: .top)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
#endif
            .navigationTitle(artist.name)
            .toolbar {
#if os(macOS)
                ToolbarItem(placement: .principal) { Text("") }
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
