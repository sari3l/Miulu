#if os(iOS)
import SwiftUI
import SwiftData
import Observation

enum PlaylistPickerCollection {
    case libraryAlbum(String, String, String?)
    case libraryPlaylist(LibraryPlaylistValue)
    case album(MusicAlbumSnapshot)
    case playlist(MusicPlaylistSnapshot)

    var title: String {
        switch self {
        case .libraryAlbum(_, let title, _): title
        case .libraryPlaylist(let value): value.name
        case .album(let value): value.title
        case .playlist(let value): value.title
        }
    }
    var artwork: String? {
        switch self {
        case .libraryAlbum(_, _, let artwork): artwork
        case .libraryPlaylist(let value): value.resolvedArtworkURL
        case .album(let value): value.artworkURL
        case .playlist(let value): value.artworkURL
        }
    }
}

@MainActor @Observable
final class PlaylistCollectionContent {
    private(set) var tracks: [Track] = []
    private(set) var isLoading = true
    private(set) var errorMessage: String?

    func load(_ collection: PlaylistPickerCollection, library: LibraryCollectionStore, search: SearchState,
              accounts: MusicAccountStore, context: ModelContext) async {
        isLoading = true; errorMessage = nil; tracks = []
        defer { isLoading = false }
        do {
            switch collection {
            case .libraryAlbum(let id, _, _):
                let presentation = LibraryBrowsePresentation()
                await presentation.load(cache: library.browseCache, context: context,
                                        request: .init(kind: .album, selectedAlbumID: id))
                try Task.checkCancellation()
                tracks = presentation.tracks
            case .libraryPlaylist(let playlist):
                if playlist.ownership == .account, playlist.lastSyncedAt == nil {
                    try await library.refreshAccountPlaylist(playlist, context: context, forceRefresh: false)
                }
                try Task.checkCancellation()
                let snapshot = LibraryReadStore.shared(in: context).snapshot
                guard let current = snapshot.playlistsByID[playlist.localID] else { throw LibraryCollectionStore.CollectionError.missingTrack }
                tracks = current.orderedTracks(in: snapshot)
            case .playlist(let playlist):
                let accountContext = SearchState.playlistContextID(for: playlist.source, accounts: accounts)
                let snapshots = try await search.publicPlaylistTracks(for: playlist, contextID: accountContext)
                try Task.checkCancellation()
                guard accountContext == SearchState.playlistContextID(for: playlist.source, accounts: accounts) else { throw CancellationError() }
                tracks = snapshots.map(CatalogSearchImporter.transientTrack)
            case .album(let album):
                let accountContext = SearchState.playlistContextID(for: album.source, accounts: accounts)
                var snapshots: [MusicTrackSnapshot] = []
                var seen = Set<String>()
                var page = 1
                while true {
                    let result = try await search.albumTracks(for: album, page: page, limit: 100)
                    try Task.checkCancellation()
                    let newTracks = result.items.filter { seen.insert($0.id).inserted }
                    snapshots += newTracks
                    guard result.hasMore else { break }
                    guard !newTracks.isEmpty else { throw MusicServiceError.invalidResponse }
                    page += 1
                }
                guard accountContext == SearchState.playlistContextID(for: album.source, accounts: accounts) else { throw CancellationError() }
                tracks = snapshots.map(CatalogSearchImporter.transientTrack)
            }
        } catch is CancellationError { }
        catch { errorMessage = error.localizedDescription }
    }
}

struct PlaylistCollectionPicker: View {
    let collection: PlaylistPickerCollection
    let session: PlaylistAddSession
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(SearchState.self) private var search
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var context
    @State private var content = PlaylistCollectionContent()
    @State private var retry = 0

    var body: some View {
        List {
            HStack(spacing: 16) {
                ArtworkView(seed: collection.title, url: collection.artwork, targetSize: 100)
                    .frame(width: 100, height: 100)
                VStack(alignment: .leading, spacing: 10) {
                    Text(collection.title).font(.headline)
                    Text("\(content.tracks.count) 首歌曲").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                PlaylistAddAllButton(tracks: content.tracks, session: session)
            }
            .padding(.vertical, 12)
            if !session.playlist.acceptsMixedSources {
                Text("此账号歌单仅添加\(session.playlist.source.displayName)的歌曲。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if content.isLoading { ProgressView("正在载入全部歌曲…") }
            else if let error = content.errorMessage {
                Text(error).foregroundStyle(.secondary)
                Button("重试") { retry += 1 }
            } else if content.tracks.isEmpty {
                Text("这里还没有歌曲").foregroundStyle(.secondary)
            }
            ForEach(content.tracks) { track in PlaylistAddTrackRow(track: track, session: session) }
        }
        .listStyle(.plain)
        .navigationTitle("添加到“\(session.playlist.name)”")
        .navigationBarTitleDisplayMode(.inline)
        .playlistMusicConfirmation()
        .task(id: retry) {
            await content.load(collection, library: library, search: search, accounts: accounts, context: context)
        }
    }
}
#endif
