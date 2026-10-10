#if os(iOS)
import Foundation
import Observation
import SwiftData

struct CarPlayRadioFeed {
    var sections: [MusicRadioSectionSnapshot] = []
    var isLoading = true
    var error: String?
}

/// Adapts the phone's content services; browsing never imports discoveries into the library.
@Observable @MainActor
final class CarPlayContentStore {
    let editorial = HomeEditorialContent()
    let artists = HomeArtistContent()
    private(set) var recommendations: [CatalogSource: MusicHomeRecommendations] = [:]
    private(set) var recommendationErrors: [CatalogSource: String] = [:]
    private(set) var radio: [CatalogSource: CarPlayRadioFeed] = [:]
    @ObservationIgnored private let services: CarPlayServices
    @ObservationIgnored private var publicTask: Task<Void, Never>?
    @ObservationIgnored private var accountTask: Task<Void, Never>?
    @ObservationIgnored private var artistTask: Task<Void, Never>?
    @ObservationIgnored private var artistProfileTask: Task<Void, Never>?
    @ObservationIgnored private var requestedArtistProfile: HomeArtistProfile?
    @ObservationIgnored private var artistLoadGeneration = UUID()
    @ObservationIgnored private var artistGeneration = UUID()
    @ObservationIgnored private var accountGeneration = UUID()
    static let accountSources: [CatalogSource] = [.netease, .qq]
    static let discoveryKinds: [MusicDiscoveryFeedKind] = [.newReleases, .newAlbums, .playlists]

    init(services: CarPlayServices) { self.services = services }

    var accountIdentity: [String] {
        Self.accountSources.map {
            "\($0.rawValue):\(services.accounts.account(for: $0)?.id ?? "signed-out"):\(services.accounts.sessionVersion(for: $0))"
        }
    }

    func load(force: Bool = false) {
        publicTask?.cancel()
        publicTask = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.editorial.load(using: self.services.discovery, forceRefresh: force) }
                for kind in Self.discoveryKinds {
                    for source in services.discovery.sources(for: kind) {
                        group.addTask { await self.services.discovery.load(.init(source: source, kind: kind), forceRefresh: force) }
                    }
                }
            }
        }
        loadAccounts(force: force)
        loadArtists(force: force)
    }

    func loadAccounts(force: Bool = false) {
        accountTask?.cancel()
        let token = UUID()
        accountGeneration = token
        recommendations = [:]
        recommendationErrors = [:]
        radio = [:]
        accountTask = Task {
            await services.accounts.bootstrap()
            guard !Task.isCancelled, token == accountGeneration else { return }
            let identity = accountIdentity
            await withTaskGroup(of: Void.self) { group in
                for source in Self.accountSources {
                    group.addTask { await self.loadRadio(source, token: token, identity: identity) }
                    group.addTask { await self.loadRecommendations(source, token: token, identity: identity, force: force) }
                }
            }
        }
    }

    private func loadRadio(_ source: CatalogSource, token: UUID, identity: [String]) async {
        do {
            let sections = try await services.accounts.radioSections(for: source)
            guard !Task.isCancelled, token == accountGeneration, identity == accountIdentity else { return }
            radio[source] = CarPlayRadioFeed(sections: sections, isLoading: false)
        } catch {
            guard !Task.isCancelled, token == accountGeneration, identity == accountIdentity else { return }
            radio[source] = CarPlayRadioFeed(isLoading: false, error: error.localizedDescription)
        }
    }

    private func loadRecommendations(_ source: CatalogSource, token: UUID, identity: [String], force: Bool) async {
        guard services.accounts.account(for: source) != nil else { return }
        do {
            let response = try await services.accounts.homeRecommendations(for: source, forceRefresh: force)
            guard !Task.isCancelled, token == accountGeneration, identity == accountIdentity else { return }
            // QQ's public new-song feed belongs in Discover, as on the phone.
            recommendations[source] = MusicHomeRecommendations(playlists: response.playlists,
                tracks: source == .qq ? [] : response.tracks)
        } catch {
            guard !Task.isCancelled, token == accountGeneration, identity == accountIdentity else { return }
            recommendationErrors[source] = error.localizedDescription
        }
    }

    func loadArtists(force: Bool = false) {
        artistProfileTask?.cancel()
        let token = UUID()
        artistGeneration = token
        artistProfileTask = Task { [weak self] in
            guard let self else { return }
            defer { if artistGeneration == token { artistProfileTask = nil } }
            do {
                try Task.checkCancellation()
                let store = LibraryReadStore.shared(in: services.context)
                let library = store.snapshot
                let profile = try await HomeArtistProfile.snapshotAsync(recent: library.recentEntries,
                    favoriteArtists: library.favoriteArtists, favoriteEntries: library.favoriteEntries,
                    albums: library.favoriteAlbums, library: library)
                guard !Task.isCancelled, artistGeneration == token, store.snapshot.revision == library.revision else { return }
                // A new preparation must not restart the same in-flight network
                // request whenever another recent-playback save arrives.
                if !force, artistTask != nil, requestedArtistProfile == profile { return }
                artistTask?.cancel()
                requestedArtistProfile = profile
                let loadToken = UUID()
                artistLoadGeneration = loadToken
                artistTask = Task { [weak self] in
                    guard let self else { return }
                    defer { if artistLoadGeneration == loadToken { artistTask = nil } }
                    await artists.load(profile: profile, using: services.search, forceRefresh: force)
                }
            } catch { /* A newer refresh or disconnect owns the next profile. */ }
        }
    }

    func stop() {
        accountGeneration = UUID()
        artistGeneration = UUID()
        artistLoadGeneration = UUID()
        publicTask?.cancel()
        accountTask?.cancel()
        artistTask?.cancel()
        artistProfileTask?.cancel()
        publicTask = nil
        accountTask = nil
        artistTask = nil
        artistProfileTask = nil
        requestedArtistProfile = nil
    }
}
#endif
