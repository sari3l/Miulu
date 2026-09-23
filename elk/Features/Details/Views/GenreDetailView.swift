import SwiftUI
import SwiftData

struct GenreDetailView: View {
    let localID: UUID
    @Query private var genres: [Genre]
    @Query(sort: \LocalTrackRecord.title) private var trackRecords: [LocalTrackRecord]
    private var tracks: [Track] { trackRecords.filter(\.isInLibrary).map { $0.projection() } }
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    init(localID: UUID) {
        self.localID = localID
        let id = localID
        _genres = Query(filter: #Predicate<Genre> { $0.localID == id })
    }

    var body: some View {
        if let genre = genres.first {
            let matchedTracks = tracks.filter {
                $0.genreName == genre.name
                    || $0.name.contains(genre.name)
                    || ($0.album?.name.contains(genre.name) ?? false)
            }
            let queue = matchedTracks.isEmpty ? tracks : matchedTracks
            List {
                ArtworkView(
                    seed: genre.artworkSeed,
                    hexColors: genre.colors,
                    cornerRadius: 14,
                    showsNote: false
                )
                .frame(height: 160)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)

                PlayShuffleButtons {
                    if let first = queue.first {
                        player.play(
                            first,
                            in: queue,
                            context: modelContext,
                            originTitle: genre.name
                        )
                    }
                } shuffle: {
                    let shuffled = queue.shuffled()
                    if let first = shuffled.first {
                        player.play(
                            first,
                            in: shuffled,
                            context: modelContext,
                            originTitle: genre.name
                        )
                    }
                }
                .listRowSeparator(.hidden)

                ForEach(queue.prefix(30)) { track in
                    TrackRow(
                        track: track,
                        playbackQueue: queue,
                        playbackQueueTitle: genre.name
                    )
                }
            }
            .listStyle(.plain)
            .navigationTitle(genre.name)
        } else {
            ContentUnavailableView("找不到分类", systemImage: "square.grid.2x2")
        }
    }
}
