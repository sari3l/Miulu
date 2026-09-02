import SwiftUI
import SwiftData

struct AlbumsView: View {
    @Query(filter: #Predicate<Album> { $0.isInLibrary == true }, sort: \Album.name)
    private var albums: [Album]

    var body: some View {
        ScrollView {
            ResponsiveMediaGrid(items: albums) { album in
                NavigationLink(value: Route.album(album.localID)) {
                    MediaCard(
                        title: album.name,
                        subtitle: album.artistName,
                        seed: albumArtworkSeed(album),
                        url: album.pictureID
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(20)
        }
        .navigationTitle("专辑")
    }
}
