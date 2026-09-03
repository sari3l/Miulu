import SwiftUI
import SwiftData

struct SongsView: View {
    @Query(filter: #Predicate<Track> { $0.isInLibrary == true }, sort: \Track.name)
    private var tracks: [Track]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        List {
            PlayShuffleButtons {
                if let first = tracks.first {
                    player.play(
                        first,
                        in: tracks,
                        context: modelContext,
                        originTitle: "歌曲"
                    )
                }
            } shuffle: {
                let shuffled = tracks.shuffled()
                if let first = shuffled.first {
                    player.play(
                        first,
                        in: shuffled,
                        context: modelContext,
                        originTitle: "歌曲"
                    )
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
            .listRowSeparator(.hidden)

            ForEach(tracks) { track in
                TrackRow(
                    track: track,
                    playbackQueue: tracks,
                    playbackQueueTitle: "歌曲"
                )
            }
        }
        .listStyle(.plain)
        .navigationTitle("歌曲")
    }
}
