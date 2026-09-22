import SwiftUI
import SwiftData

struct CatalogFavoriteButton: View {
    enum Target: Hashable {
        case artist(MusicArtistSnapshot)
        case album(MusicAlbumSnapshot)
    }
    let target: Target
    var tracks: [MusicTrackSnapshot] = []
    @Environment(\.appTheme) private var appTheme
    @Environment(\.modelContext) private var context
    @Environment(\.catalogLibraryMetadata) private var metadata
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
                    LibraryFavoriteButton(isFavorite: $record.isFavorite, name: MusicDisplayText.simplified(snapshot.name), usesToolbarStyle: true)
                } else { pendingButton }
            case .album(let snapshot):
                if let record = albums.first?.localRecord {
                    @Bindable var record = record
                    LibraryFavoriteButton(isFavorite: $record.isFavorite, name: MusicDisplayText.simplified(snapshot.title), usesToolbarStyle: true)
                } else { pendingButton }
            }
        }
        .alert("收藏状态加载失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("重试", action: prepare)
            Button("取消", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private var pendingButton: some View {
        Button(action: prepare) {
            Label(isFavorite ? "取消收藏" : "收藏", systemImage: isFavorite ? "star.fill" : "star")
                .labelStyle(.iconOnly)
                .foregroundStyle(isFavorite ? appTheme.accentForeground : Color.primary)
        }
    }

    private var isFavorite: Bool {
        switch target {
        case .artist(let value): metadata.isFavorite(.artist(value))
        case .album(let value): metadata.isFavorite(.album(value))
        }
    }

    private func prepare() {
        do {
            switch target {
            case .artist(let artist): try CatalogFavoriteStore.artist(artist, in: context).localRecord?.isFavorite.toggle()
            case .album(let album): try CatalogFavoriteStore.album(album, in: context).localRecord?.isFavorite.toggle()
            }
            try context.save()
        } catch { errorMessage = error.localizedDescription }
    }

}
