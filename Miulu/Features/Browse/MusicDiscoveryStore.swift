import Foundation
import Observation
import OSLog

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

nonisolated enum MusicDiscoverySectionStatus: Sendable {
    case content
    case loading
    case unavailable
    case empty
}

nonisolated protocol MusicDiscoveryLoading: Sendable {
    var sources: [CatalogSource] { get }
    var albumSources: [CatalogSource] { get }
    func load(_ request: MusicDiscoveryRequest) async throws -> MusicDiscoveryFeed
}

extension MusicDiscoveryLoading {
    nonisolated var albumSources: [CatalogSource] { [] }
}

@Observable
@MainActor
final class MusicDiscoveryFeedState {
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
    private static let logger = Logger(subsystem: "app.eonsen.elk", category: "MusicDiscovery")
    private(set) var sources: [CatalogSource]
    private(set) var albumSources: [CatalogSource]
    @ObservationIgnored private var states: [MusicDiscoveryRequest: MusicDiscoveryFeedState] = [:]
    @ObservationIgnored private let service: any MusicDiscoveryLoading
    @ObservationIgnored private let cacheLifetime: TimeInterval
    @ObservationIgnored private var requests: [MusicDiscoveryRequest: Task<Void, Never>] = [:]
    @ObservationIgnored private var requestIDs: [MusicDiscoveryRequest: UUID] = [:]

    init(service: any MusicDiscoveryLoading, cacheLifetime: TimeInterval = 15 * 60) {
        self.service = service
        self.sources = CatalogSourcePriority.ordered(service.sources, by: { $0 })
        self.albumSources = CatalogSourcePriority.ordered(service.albumSources.filter { service.sources.contains($0) }, by: { $0 })
        self.cacheLifetime = cacheLifetime
    }

    func state(for request: MusicDiscoveryRequest) -> MusicDiscoveryFeedState {
        if let state = states[request] { return state }
        // Keep the first empty state alive: views can observe it before a load
        // begins without subscribing to changes in every other feed.
        let state = MusicDiscoveryFeedState()
        states[request] = state
        return state
    }

    func sources(for kind: MusicDiscoveryFeedKind) -> [CatalogSource] {
        kind == .newAlbums ? albumSources : sources
    }

    func sourceAvailabilityDidChange() {
        sources = CatalogSourcePriority.ordered(service.sources, by: { $0 })
        albumSources = CatalogSourcePriority.ordered(service.albumSources.filter(sources.contains), by: { $0 })
        for request in Array(states.keys) where !sources(for: request.kind).contains(request.source) {
            requests.removeValue(forKey: request)?.cancel()
            requestIDs[request] = nil
            states[request] = nil
        }
    }

    /// A failed provider is diagnostic information while another can serve the
    /// shelf. Both iOS and CarPlay use this aggregate, including cached content.
    func sectionStatus(for kind: MusicDiscoveryFeedKind) -> MusicDiscoverySectionStatus {
        var waiting = false
        var failed = false
        for source in sources(for: kind) {
            let state = state(for: .init(source: source, kind: kind))
            let hasContent: Bool
            switch kind {
            case .playlists: hasContent = !state.feed.playlists.isEmpty
            case .newReleases: hasContent = !state.feed.tracks.isEmpty
            case .newAlbums: hasContent = !state.feed.albums.isEmpty
            }
            if hasContent { return .content }
            waiting = waiting || state.isLoading || (state.loadedAt == nil && state.errorMessage == nil)
            failed = failed || state.errorMessage != nil
        }
        if waiting { return .loading }
        return failed ? .unavailable : .empty
    }

    func load(_ request: MusicDiscoveryRequest, forceRefresh: Bool = false) async {
        guard sources(for: request.kind).contains(request.source) else { return }
        guard request.theme == nil || request.kind == .playlists else { return }
        if let running = requests[request] {
            await running.value
            return
        }
        let state = state(for: request)
        if !forceRefresh, let loadedAt = state.loadedAt,
           Date.now.timeIntervalSince(loadedAt) < cacheLifetime {
            return
        }

        state.isLoading = true
        state.errorMessage = nil
        let id = UUID()
        requestIDs[request] = id
        let task = Task {
            defer {
                state.isLoading = false
                if requestIDs[request] == id {
                    requests[request] = nil
                    requestIDs[request] = nil
                }
            }
            do {
                let feed = try await service.load(request)
                try Task.checkCancellation()
                guard requestIDs[request] == id, sources(for: request.kind).contains(request.source) else { return }
                guard feed.playlists.allSatisfy({ $0.source == request.source }),
                      feed.tracks.allSatisfy({ $0.source == request.source }),
                      feed.albums.allSatisfy({ $0.source == request.source }) else {
                    throw MusicServiceError.invalidResponse
                }
                state.feed = feed
                state.loadedAt = .now
            } catch is CancellationError {
                // A cancelled fetch remains retryable rather than becoming an empty feed.
            } catch {
                let message = error.localizedDescription
                Self.logger.error("Public feed failed source=\(request.source.rawValue, privacy: .public) kind=\(request.kind.rawValue, privacy: .public) error=\(message, privacy: .private)")
                state.errorMessage = message
            }
        }
        requests[request] = task
        await task.value
    }
}
