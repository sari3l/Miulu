import SwiftUI
import SwiftData

struct LibraryHomeView: View {
    @Query private var entries: [PlaylistEntry]
    @Environment(LibraryCollectionStore.self) private var collectionStore
    @Environment(\.modelContext) private var context
    @State private var searchText = ""
    private var albums: [LibraryAlbumGroup] {
        let library = collectionStore.snapshotCache.snapshot(entries: entries, context: context)
        return library.recentlyAddedAlbums.filter {
            searchText.isEmpty || $0.title.localizedStandardContains(searchText)
        }
    }
#if !os(macOS) && !os(iOS)
    @State private var isShowingAccounts = false
#endif

    var body: some View {
        List {
            Section {
                NavigationLink(value: Route.libraryPlaylists) {
                    LibraryLinkRow(title: "播放列表", systemImage: "music.note.list")
                }
                NavigationLink(value: Route.libraryArtists) {
                    LibraryLinkRow(title: "艺人", systemImage: "music.mic")
                }
                NavigationLink(value: Route.libraryAlbums) {
                    LibraryLinkRow(title: "专辑", systemImage: "square.stack")
                }
                NavigationLink(value: Route.librarySongs) {
                    LibraryLinkRow(title: "歌曲", systemImage: "music.note")
                }
            }

            if !albums.isEmpty {
                Section("最近添加") {
                    ForEach(albums.prefix(8)) { album in
                        NavigationLink(value: Route.libraryAlbum(album.id)) {
                            HStack(spacing: 12) {
                                ArtworkView(
                                    seed: album.id,
                                    url: album.artworkURL,
                                    cornerRadius: 6,
                                    targetSize: 50
                                )
                                .frame(width: 50, height: 50)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(MusicDisplayText.simplified(album.title))
                                    Text(MusicDisplayText.simplified(album.artistName))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("资料库")
#if os(iOS)
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 58)
#else
        .librarySearch($searchText, prompt: "在资料库中查找")
#endif
        .loadLibraryPlaylists()
#if !os(macOS) && !os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("音乐账号", systemImage: "person.crop.circle") {
                    isShowingAccounts = true
                }
                .accessibilityLabel("管理音乐账号")
            }
        }
        .popover(isPresented: $isShowingAccounts) {
            MusicAccountsPopover()
        }
#endif
    }
}
