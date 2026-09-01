import Foundation
import Observation

@Observable
@MainActor
final class MusicAccountStore {
    private enum HomeRecommendationCacheEntry {
        case loaded(accountID: String, recommendations: MusicHomeRecommendations)
        case failed(accountID: String, message: String)

        var accountID: String {
            switch self {
            case .loaded(let accountID, _), .failed(let accountID, _):
                accountID
            }
        }
    }

    private struct HomeRecommendationLoad {
        let id: UUID
        let accountID: String
        let task: Task<MusicHomeRecommendations, Error>
    }

    private(set) var accounts: [CatalogSource: MusicSourceAccount] = [:]
    private(set) var isBootstrapping = false
    private(set) var hasBootstrapped = false
    var pendingLoginSource: CatalogSource?

    @ObservationIgnored private let registry: MusicSourceRegistry
    @ObservationIgnored private var sessionEventTask: Task<Void, Never>?
    @ObservationIgnored private var homeRecommendationCache: [
        CatalogSource: HomeRecommendationCacheEntry
    ] = [:]
    @ObservationIgnored private var homeRecommendationLoads: [
        CatalogSource: HomeRecommendationLoad
    ] = [:]

    init(registry: MusicSourceRegistry) {
        self.registry = registry
        sessionEventTask = Task { [weak self] in
            let events = await MusicSessionEventBus.shared.events()
            for await source in events {
                guard !Task.isCancelled else { return }
                self?.invalidateHomeRecommendations(for: source)
                self?.accounts[source] = nil
            }
        }
    }

    var supportedSources: [CatalogSource] { registry.accountSources }

    var loggedInSources: [CatalogSource] {
        registry.accountSources.filter { accounts[$0] != nil }
    }

    var activeAccounts: [MusicSourceAccount] {
        loggedInSources.compactMap { accounts[$0] }
    }

    var primaryAccount: MusicSourceAccount? {
        activeAccounts.first
    }

    func account(for source: CatalogSource) -> MusicSourceAccount? {
        accounts[source]
    }

    func requestLogin(for source: CatalogSource) {
        guard registry.accountService(for: source) != nil else { return }
        pendingLoginSource = source
    }

    func bootstrap() async {
        guard !hasBootstrapped, !isBootstrapping else { return }
        isBootstrapping = true
        defer {
            isBootstrapping = false
            hasBootstrapped = true
        }

        for source in registry.accountSources {
            guard let service = registry.accountService(for: source) else { continue }
            if let account = await service.restoreAccount() {
                accounts[source] = account
            }
        }
    }

    func beginQRCodeLogin(
        for source: CatalogSource,
        method: MusicLoginMethod
    ) async throws -> MusicLoginTicket {
        guard let service = registry.accountService(for: source) else {
            throw MusicServiceError.sourceUnavailable
        }
        guard service.supportedLoginMethods.contains(method) else {
            throw MusicServiceError.requestFailed("该音乐服务不支持所选登录方式")
        }
        return try await service.beginQRCodeLogin(method: method)
    }

    func pollQRCodeLogin(_ ticket: MusicLoginTicket) async throws -> MusicLoginState {
        guard let service = registry.accountService(for: ticket.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        let state = try await service.pollQRCodeLogin(ticket)
        if case .authenticated(let account) = state {
            if homeRecommendationCache[account.source]?.accountID != account.id {
                invalidateHomeRecommendations(for: account.source)
            }
            accounts[account.source] = account
        }
        return state
    }

    func homeRecommendations(
        for source: CatalogSource,
        forceRefresh: Bool = false
    ) async throws -> MusicHomeRecommendations {
        let account = try currentAccount(for: source)
        guard let service = registry.homeRecommendationService(for: source),
              service.source == source else {
            throw MusicServiceError.sourceUnavailable
        }

        if forceRefresh {
            invalidateHomeRecommendations(for: source)
        } else if let cached = homeRecommendationCache[source],
                  cached.accountID == account.id {
            switch cached {
            case .loaded(_, let recommendations):
                return recommendations
            case .failed(_, let message):
                throw MusicServiceError.requestFailed(message)
            }
        } else if let load = homeRecommendationLoads[source],
                  load.accountID == account.id {
            let recommendations = try await load.task.value
            try validateHomeRecommendations(
                recommendations,
                source: source,
                account: account
            )
            return recommendations
        }

        let loadID = UUID()
        let task = Task {
            try await service.homeRecommendations(for: account)
        }
        homeRecommendationLoads[source] = HomeRecommendationLoad(
            id: loadID,
            accountID: account.id,
            task: task
        )

        do {
            let recommendations = try await task.value
            try validateHomeRecommendations(
                recommendations,
                source: source,
                account: account
            )
            homeRecommendationCache[source] = .loaded(
                accountID: account.id,
                recommendations: recommendations
            )
            finishHomeRecommendationLoad(source: source, id: loadID)
            return recommendations
        } catch {
            finishHomeRecommendationLoad(source: source, id: loadID)
            guard !(error is CancellationError), accounts[source] == account else {
                throw CancellationError()
            }
            homeRecommendationCache[source] = .failed(
                accountID: account.id,
                message: error.localizedDescription
            )
            throw error
        }
    }

    func playlistTracks(
        for playlist: MusicPlaylistSnapshot
    ) async throws -> [MusicTrackSnapshot] {
        let account = try currentAccount(for: playlist.source)
        guard playlist.ownerAccountID == account.userID else {
            throw MusicServiceError.requestFailed("该推荐歌单不属于当前登录账号")
        }
        guard let service = registry.accountPlaylistService(for: playlist.source),
              service.source == playlist.source else {
            throw MusicServiceError.sourceUnavailable
        }

        let tracks = try await service.playlistTracks(id: playlist.externalID)
        guard accounts[playlist.source] == account else { throw CancellationError() }
        guard tracks.allSatisfy({ $0.source == playlist.source }) else {
            throw MusicServiceError.invalidResponse
        }
        return tracks
    }

    func logout(_ source: CatalogSource) async {
        guard let service = registry.accountService(for: source) else { return }
        await service.logout()
        invalidateHomeRecommendations(for: source)
        accounts[source] = nil
        if pendingLoginSource == source {
            pendingLoginSource = nil
        }
    }

    private func currentAccount(for source: CatalogSource) throws -> MusicSourceAccount {
        guard let account = accounts[source], account.source == source else {
            throw MusicServiceError.loginRequired
        }
        return account
    }

    private func finishHomeRecommendationLoad(source: CatalogSource, id: UUID) {
        guard homeRecommendationLoads[source]?.id == id else { return }
        homeRecommendationLoads[source] = nil
    }

    private func validateHomeRecommendations(
        _ recommendations: MusicHomeRecommendations,
        source: CatalogSource,
        account: MusicSourceAccount
    ) throws {
        guard accounts[source] == account else { throw CancellationError() }
        guard recommendations.playlists.allSatisfy({ playlist in
            playlist.source == source && playlist.ownerAccountID == account.userID
        }), recommendations.tracks.allSatisfy({ $0.source == source }) else {
            throw MusicServiceError.invalidResponse
        }
    }

    private func invalidateHomeRecommendations(for source: CatalogSource) {
        homeRecommendationLoads[source]?.task.cancel()
        homeRecommendationLoads[source] = nil
        homeRecommendationCache[source] = nil
    }
}
