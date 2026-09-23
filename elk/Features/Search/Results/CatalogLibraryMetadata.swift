import SwiftData
import SwiftUI

/// Resolve provider IDs through the same saved identities as the library.
/// Build once at the page boundary, not with a database query in every card.
struct CatalogLibraryMetadata {
    var favorites: Set<String> = []
    var identities: [String: String] = [:]

    static func key(_ id: CatalogEntityID) -> String {
        "\(id.source.rawValue):\(id.kind.rawValue):\(id.providerID)"
    }

    func isFavorite(_ item: BestSearchResult) -> Bool {
        switch item {
        case .artist(let value): value.providerIDs.contains { favorites.contains(Self.key($0)) }
        case .album(let value): value.providerIDs.contains { favorites.contains(Self.key($0)) }
        case .track(let value): value.providerReferences.contains { favorites.contains($0.searchID) }
        }
    }
}

private struct CatalogLibraryMetadataKey: EnvironmentKey {
    static let defaultValue = CatalogLibraryMetadata()
}

extension EnvironmentValues {
    var catalogLibraryMetadata: CatalogLibraryMetadata {
        get { self[CatalogLibraryMetadataKey.self] }
        set { self[CatalogLibraryMetadataKey.self] = newValue }
    }
}

extension View {
    func catalogLibraryMetadata() -> some View { modifier(CatalogLibraryMetadataModifier()) }
}

private struct CatalogLibraryMetadataModifier: ViewModifier {
    @Query private var artists: [LocalArtistRecord]
    @Query private var albums: [LocalAlbumRecord]
    @Query private var tracks: [LocalTrackRecord]
    @Query(filter: #Predicate<PlaylistEntry> { $0.playlist?.kindRaw == "favorites" }) private var favorites: [PlaylistEntry]

    func body(content: Content) -> some View {
        var value = CatalogLibraryMetadata()
        for record in artists {
            let ids = record.providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogEntityID].self, from: $0) } ?? []
            for id in ids {
                let key = CatalogLibraryMetadata.key(id)
                value.identities[key] = record.localID.uuidString
                if record.isFavorite { value.favorites.insert(key) }
            }
            for artist in record.variants {
                let key = "\(artist.sourceRaw):artist:\(artist.providerID)"
                value.identities[key] = record.localID.uuidString
                if record.isFavorite { value.favorites.insert(key) }
            }
        }
        for record in albums {
            let ids = record.providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogEntityID].self, from: $0) } ?? []
            for id in ids {
                let key = CatalogLibraryMetadata.key(id)
                value.identities[key] = record.localID.uuidString
                if record.isFavorite { value.favorites.insert(key) }
            }
            for album in record.variants {
                let key = "\(album.sourceRaw):album:\(album.providerID)"
                value.identities[key] = record.localID.uuidString
                if record.isFavorite { value.favorites.insert(key) }
            }
        }
        for record in tracks {
            let refs = record.providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogTrackReference].self, from: $0) } ?? []
            for ref in refs { value.identities[ref.searchID] = record.localID.uuidString }
            for track in record.variants {
                value.identities["\(track.sourceRaw):track:\(track.playbackID)"] = record.localID.uuidString
            }
        }
        for entry in favorites where entry.playlist?.ownership == .local {
            let refs = entry.resolvedTrack?.identityRecord?.providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogTrackReference].self, from: $0) } ?? []
            value.favorites.formUnion(refs.map(\.searchID))
            for track in entry.resolvedTrack?.playbackVariants ?? [] {
                value.favorites.insert("\(track.sourceRaw):track:\(track.playbackID)")
            }
        }
        return content.environment(\.catalogLibraryMetadata, value)
    }
}
