import SwiftUI
import SwiftData

struct CatalogFavoriteButton: View {
    enum Target: Hashable {
        case artist(MusicArtistSnapshot)
        case album(MusicAlbumSnapshot)
    }
    let target: Target
    var tracks: [MusicTrackSnapshot] = []
    @Environment(\.modelContext) private var context
    @Query private var artists: [Artist]
    @Query private var albums: [Album]
    @State private var errorMessage: String?

    init(target: Target, tracks: [MusicTrackSnapshot] = []) {
        self.target = target
        self.tracks = tracks
        let source: String
        let id: String
        switch target {
        case .artist(let artist): source = artist.source.rawValue; id = artist.providerID
        case .album(let album): source = album.source.rawValue; id = album.providerID
        }
        _artists = Query(filter: #Predicate<Artist> { $0.sourceRaw == source && $0.providerID == id })
        _albums = Query(filter: #Predicate<Album> { $0.sourceRaw == source && $0.providerID == id })
    }

    var body: some View {
        Group {
            switch target {
            case .artist(let snapshot):
                if let record = artists.first?.localRecord {
                    @Bindable var record = record
                    LibraryFavoriteButton(isFavorite: $record.isFavorite, name: snapshot.name, usesToolbarStyle: true)
                } else { pendingButton }
            case .album(let snapshot):
                if let record = albums.first?.localRecord {
                    @Bindable var record = record
                    LibraryFavoriteButton(isFavorite: $record.isFavorite, name: snapshot.title, usesToolbarStyle: true)
                } else { pendingButton }
            }
        }
        .task(id: Preparation(target: target, tracks: tracks)) { prepare() }
        .alert("收藏状态加载失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("重试", action: prepare)
            Button("取消", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private var pendingButton: some View {
        Button("加载收藏状态", systemImage: "star", action: prepare)
            .labelStyle(.iconOnly)
    }

    private func prepare() {
        do {
            try CatalogFavoriteStore.prepare(tracks: tracks, in: context)
            switch target {
            case .artist(let artist): _ = try CatalogFavoriteStore.artist(artist, in: context)
            case .album(let album): _ = try CatalogFavoriteStore.album(album, in: context)
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private struct Preparation: Hashable {
        let target: Target
        let tracks: [MusicTrackSnapshot]
    }
}
