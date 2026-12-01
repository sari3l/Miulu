import Foundation
import MusicKit

nonisolated struct MusicDiscoveryService: MusicDiscoveryLoading {
    let registry: MusicSourceRegistry
    private let categories = DiscoveryCategoryDirectory()

    var sources: [CatalogSource] {
        registry.catalogSources.filter {
            registry.discoveryService(for: $0) != nil
                && ($0 != .appleMusic || MusicAuthorization.currentStatus == .authorized)
        }
    }

    var albumSources: [CatalogSource] {
        sources.filter { registry.catalogService(for: $0) is any MusicAlbumDiscoverySourceService }
    }

    func load(_ request: MusicDiscoveryRequest) async throws -> MusicDiscoveryFeed {
        guard let service = registry.discoveryService(for: request.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        switch request.kind {
        case .playlists:
            if request.source == .appleMusic {
                return MusicDiscoveryFeed(playlists: try await AppleMusicCatalog.playlists(category: nil, theme: request.theme))
            }
            let category: SearchBrowseCategory
            if let theme = request.theme {
                guard let resolved = try await categories.category(for: theme, source: request.source) else {
                    return MusicDiscoveryFeed()
                }
                category = resolved
            } else {
                category = SearchBrowseCategory(
                    source: request.source,
                    providerID: request.source == .qq ? "10000000" : "全部",
                    title: "热门歌单", group: "音乐"
                )
            }
            let playlists = try await SearchBrowseService().playlists(category: category, page: 0)
            var seen = Set<String>()
            return MusicDiscoveryFeed(playlists: Array(playlists.filter {
                seen.insert($0.id).inserted
            }.prefix(request.theme == nil ? 24 : 20)))
        case .newReleases:
            let tracks = try await service.newReleaseTracks()
            var seen = Set<String>()
            return MusicDiscoveryFeed(tracks: tracks.filter { seen.insert($0.id).inserted })
        case .newAlbums:
            guard let albumsService = registry.catalogService(for: request.source) as? any MusicAlbumDiscoverySourceService else {
                throw MusicServiceError.sourceUnavailable
            }
            let albums = try await albumsService.newReleaseAlbums()
            var seen = Set<CatalogEntityID>()
            return MusicDiscoveryFeed(albums: Array(albums.filter { seen.insert($0.id).inserted }.prefix(12)))
        }
    }
}

private actor DiscoveryCategoryDirectory {
    private var cached: [CatalogSource: (Date, [SearchBrowseCategory])] = [:]
    private var pending: [CatalogSource: Task<[SearchBrowseCategory], Error>] = [:]

    func category(for theme: MusicDiscoveryTheme, source: CatalogSource) async throws -> SearchBrowseCategory? {
        let items: [SearchBrowseCategory]
        if let (date, list) = cached[source], Date.now.timeIntervalSince(date) < 86_400 {
            items = list
        } else {
            let task = pending[source] ?? Task { try await SearchBrowseService().categories(source: source) ?? [] }
            pending[source] = task
            defer { pending[source] = nil }
            items = try await task.value
            cached[source] = (.now, items)
        }
        return theme.categoryNames.lazy.compactMap { name in items.first { $0.title == name } }.first
    }
}
