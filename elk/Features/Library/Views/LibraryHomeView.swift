import SwiftUI
import SwiftData

struct LibraryHomeView: View {
    @Query(sort: \Album.addedAt, order: .reverse) private var albums: [Album]
#if !os(macOS)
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

            Section("最近添加") {
                ForEach(albums.prefix(8)) { album in
                    NavigationLink(value: Route.album(album.localID)) {
                        HStack(spacing: 12) {
                            ArtworkView(
                                seed: albumArtworkSeed(album),
                                url: album.pictureID,
                                cornerRadius: 6,
                                targetSize: 50
                            )
                            .frame(width: 50, height: 50)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.name)
                                Text(album.artistName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("资料库")
#if !os(macOS)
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
