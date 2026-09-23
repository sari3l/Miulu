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
    @Query private var artists: [LocalArtistRecord]
    @Query private var albums: [LocalAlbumRecord]
    @State private var errorMessage: String?

    init(target: Target, tracks: [MusicTrackSnapshot] = []) {
        self.target = target
        self.tracks = tracks
    }

    var body: some View {
        Group {
            switch target {
            case .artist(let snapshot):
                if let record = artists.first(where: { !Set($0.providerIDs).isDisjoint(with: snapshot.providerIDs) }) {
                    @Bindable var record = record
                    LibraryFavoriteButton(isFavorite: $record.isFavorite, name: MusicDisplayText.simplified(snapshot.name), usesToolbarStyle: true)
                } else { pendingButton }
            case .album(let snapshot):
                if let record = albums.first(where: { !Set($0.providerIDs).isDisjoint(with: snapshot.providerIDs) }) {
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
            case .artist(let artist): try CatalogFavoriteStore.artist(artist, in: context).identityRecord?.isFavorite.toggle()
            case .album(let album): try CatalogFavoriteStore.album(album, in: context).identityRecord?.isFavorite.toggle()
            }
            try context.save()
        } catch { errorMessage = error.localizedDescription }
    }

}
