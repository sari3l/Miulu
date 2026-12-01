import SwiftData
import SwiftUI

/// Resolve provider IDs through the same saved identities as the library.
/// Build once at the page boundary, not with a database query in every card.
nonisolated struct CatalogLibraryMetadata: Equatable, Sendable {
    struct Membership: Equatable, Sendable {
        var recordingIDs: Set<String> = []
        var legacySourceIdentities: Set<String> = []
        var accountSourceIdentities: Set<String> = []
    }
    /// A completed snapshot's identity keeps view/task invalidation independent
    /// of library size. Content comparison happens only in the background loader.
    let revision = UUID()
    var playlists: [PlaylistSearchSnapshot] = []
    var favorites: Set<String> = []
    var identities: [String: String] = [:]
    var memberships: [UUID: Membership] = [:]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.favorites == rhs.favorites && lhs.identities == rhs.identities
            && lhs.memberships == rhs.memberships && lhs.playlists == rhs.playlists
    }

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

    /// Cost depends only on the result's few provider aliases, never on the
    /// destination's size. Account membership keeps the exact remote endpoint.
    func contains(result: MusicTrackSnapshot, playlistID: UUID, ownership: PlaylistOwnership) -> Bool {
        guard let membership = memberships[playlistID] else { return false }
        let sourceIdentity = "\(result.source.rawValue):\(result.playbackID)"
        if ownership == .account { return membership.accountSourceIdentities.contains(sourceIdentity) }
        if membership.legacySourceIdentities.contains(sourceIdentity) { return true }
        return result.providerReferences.contains {
            identities[$0.searchID].map { membership.recordingIDs.contains($0) } ?? false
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
    @Environment(\.modelContext) private var context
    @State private var presentation = CatalogLibraryMetadataPresentation()

    func body(content: Content) -> some View {
        content.environment(\.catalogLibraryMetadata, presentation.value)
            .task(id: presentation.key(in: context)) {
                await presentation.load(in: context)
            }
    }
}

nonisolated struct CatalogLibraryMetadataSnapshot: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        let localID: String?
        let references: Data?
        let isTrack: Bool
        let isFavorite: Bool
        let variantKeys: [String]
    }
    struct Entry: Equatable, Sendable {
        let playlistID: UUID
        let recordID: String?
        let usesRecordProvider: Bool
        let providerReference: Data?
        let legacySourceIdentity: String?
        var searchText: PlaylistSearchSnapshot.TrackText? = nil
    }
    let rows: [Row]
    var entries: [Entry] = []
    var playlists: [PlaylistSearchSnapshot] = []

    func resolve() -> CatalogLibraryMetadata {
        var value = CatalogLibraryMetadata()
        let decoder = JSONDecoder()
        var recordSources: [String: String] = [:]
        for row in rows {
            guard !Task.isCancelled else { return value }
            let decodedKeys: [String]
            if row.isTrack {
                let references = row.references.flatMap { try? decoder.decode([CatalogTrackReference].self, from: $0) } ?? []
                decodedKeys = references.map(\.searchID)
                if let recordID = row.localID,
                   let reference = CatalogSourcePriority.ordered(references, by: { $0.id.source }).first {
                    recordSources[recordID] = "\(reference.id.source.rawValue):\(reference.playbackID)"
                }
            } else {
                decodedKeys = (row.references.flatMap { try? decoder.decode([CatalogEntityID].self, from: $0) } ?? []).map(CatalogLibraryMetadata.key)
            }
            for key in decodedKeys + row.variantKeys {
                if let id = row.localID { value.identities[key] = id }
                if row.isFavorite { value.favorites.insert(key) }
            }
        }
        var playlistTracks: [UUID: [PlaylistSearchSnapshot.TrackText]] = [:]
        for entry in entries {
            guard !Task.isCancelled else { return value }
            if let text = entry.searchText { playlistTracks[entry.playlistID, default: []].append(text) }
            if let recordID = entry.recordID {
                value.memberships[entry.playlistID, default: .init()].recordingIDs.insert(recordID)
            } else if let source = entry.legacySourceIdentity {
                value.memberships[entry.playlistID, default: .init()].legacySourceIdentities.insert(source)
            }
            let source: String?
            if entry.usesRecordProvider {
                if let reference = entry.providerReference.flatMap({ try? decoder.decode(CatalogTrackReference.self, from: $0) }) {
                    source = "\(reference.id.source.rawValue):\(reference.playbackID)"
                } else {
                    source = entry.recordID.flatMap { recordSources[$0] } ?? "mock:"
                }
            } else { source = entry.legacySourceIdentity }
            if let source { value.memberships[entry.playlistID, default: .init()].accountSourceIdentities.insert(source) }
        }
        value.playlists = playlists.map {
            PlaylistSearchSnapshot(id: $0.id, name: $0.name, description: $0.description,
                                   tracks: playlistTracks[$0.id] ?? [])
        }
        return value
    }
}
