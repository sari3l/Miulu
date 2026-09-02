import SwiftUI
import SwiftData

struct ArtistsView: View {
    @Query(filter: #Predicate<Artist> { $0.isInLibrary == true }, sort: \Artist.name)
    private var artists: [Artist]

    var body: some View {
        List(artists) { artist in
            NavigationLink(value: Route.artist(artist.localID)) {
                HStack(spacing: 12) {
                    ArtworkView(
                        seed: artistArtworkSeed(artist),
                        url: artist.artworkURL,
                        cornerRadius: 22,
                        showsNote: false,
                        targetSize: 44
                    )
                    .frame(width: 44, height: 44)
                    Text(artist.name)
                }
            }
        }
        .navigationTitle("艺人")
    }
}
