import SwiftUI
import SwiftData

struct GenreDetailView: View {
    let localID: UUID
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    @Environment(\.modelContext) private var readContext
    private var genres: [LibraryGenreValue] {
        libraryRead.resolve(.genre, id: localID).flatMap { libraryRead.genresByID[$0] }.map { [$0] } ?? []
    }
    @State private var presentation = LibraryBrowsePresentation()
    @Environment(LibraryCollectionStore.self) private var collection
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    init(localID: UUID) {
        self.localID = localID
    }

    var body: some View {
        if let genre = genres.first {
            let request = LibraryBrowseRequest(kind: .genre, genreName: genre.name)
            let queue = presentation.tracks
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
            .overlay { if presentation.isLoading && queue.isEmpty { ProgressView() } }
            .task(id: presentation.key(cache: collection.browseCache, context: modelContext, request: request)) {
                await presentation.load(cache: collection.browseCache, context: modelContext, request: request)
            }
            .loadLibraryPlaylists()
        } else {
            ContentUnavailableView("找不到分类", systemImage: "square.grid.2x2")
        }
    }
}
