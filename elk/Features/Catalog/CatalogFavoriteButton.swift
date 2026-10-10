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
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var artists: [LibraryArtistValue] { libraryRead.artists }
    private var albums: [LibraryAlbumValue] { libraryRead.albums }
    @State private var errorMessage: String?
    @State private var operationID: UUID?

    init(target: Target, tracks: [MusicTrackSnapshot] = []) {
        self.target = target
        self.tracks = tracks
    }

    var body: some View {
        Group {
            switch target {
            case .artist(let snapshot):
                if let record = artists.first(where: { !Set($0.providerIDs).isDisjoint(with: snapshot.providerIDs) }) {
                    LibraryFavoriteButton(target: .artist(record.localID), isFavorite: record.isFavorite, name: MusicDisplayText.simplified(snapshot.name), usesToolbarStyle: true)
                } else { pendingButton }
            case .album(let snapshot):
                if let record = albums.first(where: { !Set($0.providerIDs).isDisjoint(with: snapshot.providerIDs) }) {
                    LibraryFavoriteButton(target: .album(record.localID), isFavorite: record.isFavorite, name: MusicDisplayText.simplified(snapshot.title), usesToolbarStyle: true)
                } else { pendingButton }
            }
        }
        .onChange(of: target) { retirePresentation() }
        .onChange(of: ObjectIdentifier(context)) { retirePresentation() }
        .onDisappear { retirePresentation() }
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
        .disabled(operationID != nil)
    }

    private var isFavorite: Bool {
        switch target {
        case .artist(let value): metadata.isFavorite(.artist(value))
        case .album(let value): metadata.isFavorite(.album(value))
        }
    }

    private func prepare() {
        guard operationID == nil else { return }
        let id = UUID()
        let requestedTarget = target
        let requestedContext = context
        let desired = !isFavorite
        operationID = id
        // Keep the accepted write alive if this pending button is replaced by
        // its canonical row or the user navigates away while the permit is busy.
        Task { @MainActor in
            defer { if operationID == id { operationID = nil } }
            do {
                switch requestedTarget {
                case .artist(let artist): try await CatalogFavoriteStore.setFavorite(desired, for: artist, in: requestedContext)
                case .album(let album): try await CatalogFavoriteStore.setFavorite(desired, for: album, in: requestedContext)
                }
            } catch is CancellationError { return }
            catch {
                guard operationID == id, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func retirePresentation() {
        operationID = nil
        errorMessage = nil
    }
}
