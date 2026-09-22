import SwiftUI
import SwiftData

struct ArtistsView: View {
    @Query private var entries: [PlaylistEntry]
    @State private var selectedArtistID: String?
    @State private var searchText = ""
    @State private var favoritesOnly = false
    @State private var sort = LibraryArtistSort.name
    @State private var sortDirection = LibrarySortDirection.ascending
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var collection
    @Environment(\.appTheme) private var appTheme
    @Environment(\.modelContext) private var context

    var body: some View {
        let library = collection.snapshotCache.snapshot(entries: entries, context: context)
        let artists = library.artists.filter {
            (!favoritesOnly || $0.record?.isFavorite == true) && (
                searchText.isEmpty || MusicDisplayText.matches($0.name, query: searchText)
                    || $0.tracks.contains { libraryTrackMatches($0, query: searchText) }
            )
        }.sorted { lhs, rhs in
            let comparison = sort == .name
                ? lhs.name.localizedStandardCompare(rhs.name)
                : libraryCompare(lhs.tracks.count, rhs.tracks.count)
            return comparison == .orderedSame ? lhs.id < rhs.id : sortDirection.includes(comparison)
        }
        let selectedArtist = artists.first { $0.id == selectedArtistID }
        let title = selectedArtist?.name ?? (favoritesOnly ? "喜爱的艺人" : "所有艺人")
        let visibleIdentities = favoritesOnly ? Set(artists.flatMap { $0.tracks.map(\.libraryIdentity) }) : nil
        let candidates = selectedArtist?.tracks ?? library.tracks.filter {
            visibleIdentities?.contains($0.libraryIdentity) ?? true
        }
        let tracks = selectedArtist.map { MusicDisplayText.matches($0.name, query: searchText) } == true
            ? candidates : candidates.filter { libraryTrackMatches($0, query: searchText) }
        GeometryReader { geometry in
            HStack(spacing: 0) {
                artistList(artists).frame(width: min(300, max(180, geometry.size.width * 0.28)))
                Divider()
                albumList(tracks: tracks, title: title, artistRecord: selectedArtist?.record)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("艺人")
        .librarySearch($searchText, prompt: "在艺人中查找")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                LibraryFilterSortMenu(allTitle: "所有艺人", favoritesOnly: $favoritesOnly,
                                      field: $sort, direction: $sortDirection)
            }
        }
        .loadLibraryPlaylists()
    }

    private func artistList(_ artists: [LibraryArtistGroup]) -> some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                Button { selectedArtistID = nil } label: {
                    Label(favoritesOnly ? "喜爱的艺人" : "所有艺人", systemImage: "music.mic")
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
                            HStack(spacing: 6) {
                                Text(artist.name).lineLimit(2)
                                if artist.record?.isFavorite == true {
                                    Image(systemName: "star.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(selectedArtistID == artist.id ? Color.white : appTheme.tint)
                                        .fixedSize()
                                        .accessibilityLabel("已收藏艺人")
                                        .help("已收藏艺人")
                                }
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

    private func albumList(tracks: [Track], title: String, artistRecord: LocalArtistRecord?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                HStack {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(title).font(.largeTitle.bold())
                            if let record = artistRecord {
                                LibraryFavoriteButton(
                                    isFavorite: Binding(get: { record.isFavorite }, set: { record.isFavorite = $0 }),
                                    name: title
                                )
                                .font(.title2)
                                .foregroundStyle(appTheme.tint)
                            }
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

private enum LibraryArtistSort: LibrarySortOption {
    case name, trackCount
    var title: String { self == .name ? "艺人" : "歌曲数量" }
}
