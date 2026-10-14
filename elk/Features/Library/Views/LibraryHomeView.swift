import SwiftUI
import SwiftData

struct LibraryHomeView: View {
    @Environment(\.modelContext) private var context
    @State private var searchText = ""
    @State private var presentation = LibraryHomePresentation()
    @State private var isCreatingPlaylist = false
#if !os(macOS) && !os(iOS)
    @State private var isShowingAccounts = false
#endif

    var body: some View {
        List {
#if os(iOS)
            MobileMusicPageHeader(title: "资料库", onCreatePlaylist: { isCreatingPlaylist = true })
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))
                .listRowSeparator(.hidden)
#endif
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

            if !presentation.albums.isEmpty {
                Section("最近添加") {
                    ForEach(presentation.albums) { album in
                        MusicArtworkNavigationLink(value: Route.libraryAlbum(album.id), matchesArtworkOnly: true) {
                            HStack(spacing: 12) {
                                ArtworkView(
                                    seed: album.id,
                                    url: album.artworkURL,
                                    cornerRadius: 6,
                                    targetSize: 50
                                )
                                .frame(width: 50, height: 50)
                                .musicArtworkSource()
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
        .sheet(isPresented: $isCreatingPlaylist) { CreateLocalPlaylistSheet() }
#endif
        .task(id: presentation.request(query: searchText, context: context)) {
            await presentation.load(in: context, query: searchText)
        }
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
