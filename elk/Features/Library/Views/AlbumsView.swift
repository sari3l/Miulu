import SwiftUI
import SwiftData

struct AlbumsView: View {
    @Query(filter: #Predicate<Album> { $0.isInLibrary == true }, sort: \Album.name)
    private var albums: [Album]

    var body: some View {
        ScrollView {
            ResponsiveMediaGrid(items: albums) { album in
                LibraryPlayableAlbumCard(
                    album: album,
                    subtitle: album.artistName
                )
            }
            .padding(20)
        }
        .navigationTitle("专辑")
    }
}
