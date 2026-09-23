import SwiftUI

struct BrowseView: View {
    @Environment(MusicDiscoveryStore.self) private var discovery
    var body: some View {
        ScrollView {
            PublicMusicDiscoveryView()
                .padding(.bottom, 20)
        }
        .refreshable {
            await withTaskGroup(of: Void.self) { group in
                for kind in [MusicDiscoveryFeedKind.newReleases, .newAlbums, .playlists] {
                    for source in discovery.sources(for: kind) {
                        group.addTask {
                            await discovery.load(MusicDiscoveryRequest(source: source, kind: kind), forceRefresh: true)
                        }
                    }
                }
            }
        }
        .navigationTitle("新发现")
    }
}
