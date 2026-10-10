import Foundation

/// Recent items may contain a provider projection, a legacy album, or just a
/// catalogue snapshot. Only a durable record ID can open a local album page.
enum HomeRecentlyPlayedAlbumDestination {
    case local(UUID)
    case catalog(MusicAlbumSnapshot)

    static func resolve(
        album: Album?,
        snapshot: MusicTrackSnapshot,
        catalogAlbumID: CatalogEntityID?,
        title: String,
        artworkURL: String?
    ) -> Self {
        if let id = album?.canonicalID { return .local(id) }
        let knownAlbum = snapshot.albumSnapshot
        let providerIdentity = catalogAlbumID ?? knownAlbum?.id
        var albumSnapshot = MusicAlbumSnapshot(
            source: providerIdentity?.source ?? snapshot.source,
            providerID: providerIdentity?.providerID ?? "display:\(title)",
            title: title,
            artists: knownAlbum?.artists ?? snapshot.artistSnapshots,
            artworkURL: artworkURL ?? knownAlbum?.artworkURL,
            releaseDate: knownAlbum?.releaseDate
        )
        albumSnapshot.alternateIDs = knownAlbum?.providerIDs.filter { $0 != albumSnapshot.id }
        return .catalog(albumSnapshot)
    }
}
