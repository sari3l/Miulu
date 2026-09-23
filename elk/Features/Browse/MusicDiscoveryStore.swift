import Foundation
import Observation

nonisolated enum MusicDiscoveryFeedKind: String, Sendable {
    case playlists
    case newReleases
    case newAlbums

    var title: String {
        switch self {
        case .playlists: "热门歌单"
        case .newReleases: "新歌精选"
        case .newAlbums: "新专辑上架"
        }
    }
}

nonisolated struct MusicDiscoveryRequest: Hashable, Sendable {
    let source: CatalogSource
    let kind: MusicDiscoveryFeedKind
    let theme: MusicDiscoveryTheme?

    init(source: CatalogSource, kind: MusicDiscoveryFeedKind, theme: MusicDiscoveryTheme? = nil) {
        self.source = source
        self.kind = kind
        self.theme = theme
    }
}

nonisolated struct MusicDiscoveryFeed: Sendable {
    var playlists: [MusicPlaylistSnapshot] = []
    var tracks: [MusicTrackSnapshot] = []
    var albums: [MusicAlbumSnapshot] = []
    var isEmpty: Bool { playlists.isEmpty && tracks.isEmpty && albums.isEmpty }
}

nonisolated protocol MusicDiscoveryLoading: Sendable {
    var sources: [CatalogSource] { get }
    var albumSources: [CatalogSource] { get }
    func load(_ request: MusicDiscoveryRequest) async throws -> MusicDiscoveryFeed
}

extension MusicDiscoveryLoading {
    nonisolated var albumSources: [CatalogSource] { [] }
}

struct MusicDiscoveryFeedState {
    var feed = MusicDiscoveryFeed()
    var isLoading = false
    var errorMessage: String?
    var loadedAt: Date?
}

/// Shared by Home and Discover. Public requests finish across tab switches and
/// never depend on login restoration or write discoveries into the local library.
@Observable
@MainActor
final class MusicDiscoveryStore {
    let sources: [CatalogSource]
    let albumSources: [CatalogSource]
    private var states: [MusicDiscoveryRequest: MusicDiscoveryFeedState] = [:]
    @ObservationIgnored private let service: any MusicDiscoveryLoading
    @ObservationIgnored private let cacheLifetime: TimeInterval
    @ObservationIgnored private var requests: [MusicDiscoveryRequest: Task<Void, Never>] = [:]

    init(service: any MusicDiscoveryLoading, cacheLifetime: TimeInterval = 15 * 60) {
        self.service = service
        self.sources = service.sources
        self.albumSources = service.albumSources.filter { service.sources.contains($0) }
        self.cacheLifetime = cacheLifetime
    }

    func state(for request: MusicDiscoveryRequest) -> MusicDiscoveryFeedState {
        states[request] ?? MusicDiscoveryFeedState()
    }

    func sources(for kind: MusicDiscoveryFeedKind) -> [CatalogSource] {
        kind == .newAlbums ? albumSources : sources
    }

    func load(_ request: MusicDiscoveryRequest, forceRefresh: Bool = false) async {
        guard sources(for: request.kind).contains(request.source) else { return }
        guard request.theme == nil || request.kind == .playlists else { return }
        if let running = requests[request] {
            await running.value
            return
        }
        let previous = state(for: request)
        if !forceRefresh, let loadedAt = previous.loadedAt,
           Date.now.timeIntervalSince(loadedAt) < cacheLifetime {
            return
        }

        states[request, default: MusicDiscoveryFeedState()].isLoading = true
        states[request]?.errorMessage = nil
        let task = Task {
            defer {
                states[request]?.isLoading = false
                requests[request] = nil
            }
            do {
                let feed = try await service.load(request)
                try Task.checkCancellation()
                guard feed.playlists.allSatisfy({ $0.source == request.source }),
                      feed.tracks.allSatisfy({ $0.source == request.source }),
                      feed.albums.allSatisfy({ $0.source == request.source }) else {
                    throw MusicServiceError.invalidResponse
                }
                states[request] = MusicDiscoveryFeedState(feed: feed, loadedAt: .now)
            } catch is CancellationError {
                // A cancelled fetch remains retryable rather than becoming an empty feed.
            } catch {
                states[request]?.errorMessage = error.localizedDescription
            }
        }
        requests[request] = task
        await task.value
    }
}
