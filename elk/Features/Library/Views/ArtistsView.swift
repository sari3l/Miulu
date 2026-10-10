import SwiftUI
import SwiftData

struct ArtistsView: View {
    @State private var presentation = LibraryBrowsePresentation()
    @State private var selectedArtistID: String?
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var resolvedArtistID: String? {
        guard let value = selectedArtistID, let id = UUID(uuidString: value) else { return selectedArtistID }
        return libraryRead.resolve(.artist, id: id)?.uuidString ?? value
    }
    @State private var searchText = ""
    @State private var favoritesOnly = false
    @State private var sort = LibraryArtistSort.name
    @State private var sortDirection = LibrarySortDirection.ascending
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var collection
    @Environment(\.appTheme) private var appTheme
    @Environment(\.modelContext) private var context

    var body: some View {
        let artists = presentation.artists
        let tracks = presentation.tracks
        let selectedArtist = presentation.selectedArtist
        let title = selectedArtist?.name ?? (favoritesOnly ? "喜爱的艺人" : "所有艺人")
        GeometryReader { geometry in
            if geometry.size.width < 600 {
                VStack(spacing: 0) {
                    compactArtistPicker(artists, title: title)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                    Divider()
                    albumList(tracks: tracks, title: title, artistRecord: selectedArtist?.record)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                HStack(spacing: 0) {
                    artistList(artists).frame(width: min(300, max(180, geometry.size.width * 0.28)))
                    Divider()
                    albumList(tracks: tracks, title: title, artistRecord: selectedArtist?.record)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("艺人")
        .task(id: presentation.key(cache: collection.browseCache, context: context, request: request)) {
            await presentation.load(cache: collection.browseCache, context: context, request: request)
        }
        .librarySearch($searchText, prompt: "在艺人中查找")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                LibraryFilterSortMenu(allTitle: "所有艺人", favoritesOnly: $favoritesOnly,
                                      field: $sort, direction: $sortDirection)
            }
        }
        .loadLibraryPlaylists()
    }

    private var request: LibraryBrowseRequest {
        LibraryBrowseRequest(kind: .artists, query: searchText, favoritesOnly: favoritesOnly,
            field: sort.rawValue, descending: sortDirection == .descending, selectedArtistID: resolvedArtistID)
    }

    private func compactArtistPicker(_ artists: [LibraryArtistGroup], title: String) -> some View {
        Menu {
            Picker("艺人", selection: $selectedArtistID) {
                Label(favoritesOnly ? "喜爱的艺人" : "所有艺人", systemImage: "music.mic")
                    .tag(Optional<String>.none)
                ForEach(artists) { artist in
                    HStack {
                        Text(artist.name)
                        if artist.record?.isFavorite == true {
                            Image(systemName: "star.fill")
                        }
                    }
                    .tag(Optional(artist.id))
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "music.mic")
                Text(title).lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("选择艺人")
        .accessibilityValue(title)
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
                                        .foregroundStyle(resolvedArtistID == artist.id ? Color.white : appTheme.tint)
                                        .fixedSize()
                                        .accessibilityLabel("已收藏艺人")
                                        .help("已收藏艺人")
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .contentShape(Rectangle())
                        .background(resolvedArtistID == artist.id ? appTheme.tint : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(resolvedArtistID == artist.id ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(resolvedArtistID == artist.id ? .isSelected : [])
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

    private func albumList(tracks: [Track], title: String, artistRecord: LibraryArtistValue?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(title).font(.largeTitle.bold())
                            if let record = artistRecord {
                                LibraryFavoriteButton(
                                    target: .artist(record.localID), isFavorite: record.isFavorite,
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
                .padding(.bottom, 36)
                if presentation.isLoading && presentation.albums.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                ForEach(presentation.albums) { album in
                    LibraryAlbumSection(album: album)
                }
                if tracks.isEmpty && !presentation.isLoading {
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

private enum LibraryArtistSort: String, LibrarySortOption {
    case name, trackCount
    var title: String { self == .name ? "艺人" : "歌曲数量" }
}
