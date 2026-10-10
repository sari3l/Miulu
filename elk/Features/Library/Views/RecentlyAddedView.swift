import SwiftUI
import SwiftData

struct RecentlyAddedView: View {
    @State private var presentation = LibraryBrowsePresentation()
    @Environment(LibraryCollectionStore.self) private var collectionStore
    @Environment(\.modelContext) private var context
    @State private var searchText = ""
    private var request: LibraryBrowseRequest {
        LibraryBrowseRequest(kind: .recentlyAdded, query: searchText,
            groupingDay: Calendar.autoupdatingCurrent.startOfDay(for: .now))
    }

    var body: some View {
        let sortedTracks = presentation.tracks
        let groups = presentation.recentGroups
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 16) {
                        Text(group.period.title)
                            .font(.title2.weight(.bold))

                        ResponsiveMediaGrid(items: group.tracks) { track in
                            LibraryPlayableTrackCard(
                                track: track,
                                subtitle: albumName(for: track),
                                playbackQueue: sortedTracks,
                                playbackQueueTitle: "最近添加"
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .overlay {
            if presentation.isLoading && sortedTracks.isEmpty { ProgressView() }
            else if sortedTracks.isEmpty {
                ContentUnavailableView(
                    "没有最近添加的歌曲",
                    systemImage: "music.note",
                    description: Text("添加到资料库的歌曲会显示在这里。")
                )
            }
        }
        .navigationTitle("最近添加")
        .librarySearch($searchText, prompt: "在最近添加中查找")
        .task(id: presentation.key(cache: collectionStore.browseCache, context: context, request: request)) {
            await presentation.load(cache: collectionStore.browseCache, context: context, request: request)
        }
        .loadLibraryPlaylists()
    }

    private func albumName(for track: Track) -> String {
        let name = track.albumName.isEmpty ? track.album?.name ?? "" : track.albumName
        return name.isEmpty ? "未知专辑" : name
    }

}
