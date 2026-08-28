import SwiftUI
import SwiftData

struct RadioView: View {
    @Query(sort: \Playlist.title) private var playlists: [Playlist]

    private var stations: [Playlist] {
        playlists.filter { $0.kind == .radio }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 220), spacing: 16)],
                spacing: 20
            ) {
                ForEach(stations) { station in
                    NavigationLink(value: Route.playlist(station.sourceKey)) {
                        VStack(alignment: .leading, spacing: 8) {
                            ArtworkView(seed: station.artworkSeed, url: station.artworkURL, cornerRadius: 12)
                                .aspectRatio(1, contentMode: .fit)
                                .overlay(alignment: .bottomLeading) {
                                    Image(systemName: "dot.radiowaves.left.and.right")
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(12)
                                }
                            Text(station.title)
                                .font(.headline)
                            Text(station.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
        .navigationTitle("电台")
    }
}
