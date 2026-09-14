import SwiftUI
import SwiftData

struct ArtistsView: View {
    @Query private var entries: [PlaylistEntry]
    @State private var selectedArtistID: String?
    @State private var searchText = ""
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var collection
    @Environment(\.appTheme) private var appTheme
    @Environment(\.modelContext) private var context

    var body: some View {
        let library = collection.snapshotCache.snapshot(entries: entries, context: context)
        let artists = library.artists.filter {
            searchText.isEmpty || $0.name.localizedStandardContains(searchText)
                || $0.tracks.contains { libraryTrackMatches($0, query: searchText) }
        }
        let selectedArtist = artists.first { $0.id == selectedArtistID }
        let title = selectedArtist?.name ?? "所有艺人"
        let candidates = selectedArtist?.tracks ?? library.tracks
        let tracks = selectedArtist?.name.localizedStandardContains(searchText) == true
            ? candidates : candidates.filter { libraryTrackMatches($0, query: searchText) }
        GeometryReader { geometry in
            HStack(spacing: 0) {
                artistList(artists).frame(width: min(300, max(180, geometry.size.width * 0.28)))
                Divider()
                albumList(tracks: tracks, title: title).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("艺人")
        .toolbar {
#if os(macOS)
                ToolbarItem(placement: .principal) { Text("") }
                    .hidden()
#endif
                ToolbarSpacer(.flexible, placement: .primaryAction)
            if let record = selectedArtist?.record {
                ToolbarItem(placement: .primaryAction) {
                    LibraryFavoriteButton(
                        isFavorite: Binding(get: { record.isFavorite }, set: { record.isFavorite = $0 }),
                        name: title,
                        usesToolbarStyle: true
                    )
                }
            }
        }
        .librarySearch($searchText, prompt: "在艺人中查找")
        .loadLibraryPlaylists()
    }

    private func artistList(_ artists: [LibraryArtistGroup]) -> some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                Button { selectedArtistID = nil } label: {
                    Label("所有艺人", systemImage: "music.mic")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                .buttonStyle(.plain)
                ForEach(artists) { artist in
                    Button { selectedArtistID = artist.id } label: {
                        HStack(spacing: 12) {
                            if let url = artist.artworkURL {
                                ArtworkView(seed: artist.id, url: url, cornerRadius: 22,
                                            showsNote: false, targetSize: 88)
                                    .frame(width: 44, height: 44)
                            } else {
                                Image(systemName: "person.crop.circle.fill")
                                    .font(.system(size: 42)).foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                            }
                            Text(artist.name).lineLimit(2)
                            if artist.record?.isFavorite == true {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(selectedArtistID == artist.id ? Color.white : appTheme.tint)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .contentShape(Rectangle())
                        .background(selectedArtistID == artist.id ? appTheme.tint : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(selectedArtistID == artist.id ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedArtistID == artist.id ? .isSelected : [])
                    .task(id: artist.id) {
                        if let record = artist.record {
                            await collection.loadArtistArtwork(record, context: context)
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    private func albumList(tracks: [Track], title: String) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                HStack {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(title).font(.largeTitle.bold())
                        }
                        Text("\(tracks.count) 首歌曲").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("播放", systemImage: "play.fill") { play(tracks, title: title) }
                        .labelStyle(.iconOnly).disabled(tracks.isEmpty)
                    Button("随机播放", systemImage: "shuffle") { play(tracks.shuffled(), title: title) }
                        .labelStyle(.iconOnly).disabled(tracks.isEmpty)
                }
                ForEach(PlaylistLibrarySnapshot.albums(in: tracks)) { album in
                    LibraryAlbumSection(album: album)
                }
                if tracks.isEmpty {
                    ContentUnavailableView("没有匹配的歌曲", systemImage: "music.mic")
                }
            }
            .padding(24)
        }
    }

    private func play(_ tracks: [Track], title: String) {
        guard let first = tracks.first else { return }
        player.play(first, in: tracks, context: context, originTitle: title)
    }
}
