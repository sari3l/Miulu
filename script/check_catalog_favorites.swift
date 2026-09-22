import Foundation
import SwiftData

// Artwork resolution is outside this identity regression.
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}

@main struct CatalogFavoriteProbe {
    @MainActor static func main() throws {
        let container = try ModelContainer(for: Schema(ElkSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        func snapshots(_ source: CatalogSource) -> (MusicArtistSnapshot, MusicAlbumSnapshot, MusicTrackSnapshot) {
            let artist = MusicArtistSnapshot(source: source, providerID: "artist", name: "Artist")
            let album = MusicAlbumSnapshot(source: source, providerID: "album", title: "Album", artists: [artist])
            let song = MusicTrackSnapshot(source: source, catalogID: "song", playbackID: "song", title: "Song", artists: ["Artist"], album: "Album", pictureID: nil, lyricID: nil, duration: 200, artistSnapshots: [artist], albumSnapshot: album)
            return (artist, album, song)
        }
        let a = snapshots(.netease), b = snapshots(.qq)
        let artistA = try CatalogFavoriteStore.artist(a.0, in: context)
        let albumA = try CatalogFavoriteStore.album(a.1, in: context)
        artistA.localRecord!.isFavorite = true
        albumA.localRecord!.isFavorite = true
        try context.save()
        try CatalogFavoriteStore.prepare(tracks: [a.2, b.2], in: context)
        let artistB = try CatalogFavoriteStore.artist(b.0, in: context)
        let albumB = try CatalogFavoriteStore.album(b.1, in: context)
        precondition(artistA.localRecord === artistB.localRecord && artistB.localRecord!.isFavorite)
        precondition(albumA.localRecord === albumB.localRecord && albumB.localRecord!.isFavorite)
        artistB.localRecord!.isFavorite = false
        precondition(!artistA.localRecord!.isFavorite && albumA.localRecord!.isFavorite)
        try context.save()
        let artistID = artistA.localRecord!.localID
        try CatalogFavoriteStore.prepare(tracks: [a.2, b.2], in: context)
        precondition(!context.hasChanges && artistA.localRecord!.localID == artistID,
                     "Repeated detail preparation must not mutate existing identities")
        let entries = try context.fetch(FetchDescriptor<PlaylistEntry>())
        precondition(entries.isEmpty)
        let other = try CatalogFavoriteStore.artist(MusicArtistSnapshot(source: .joox, providerID: "different", name: "Artist"), in: context)
        precondition(other.localRecord !== artistA.localRecord)
        print("PASS: detail favorites survive later cross-source linking; artist/album favorites independent; no playlist membership; ambiguous names separate")
    }
}
