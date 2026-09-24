import Foundation
import Observation

@Observable
@MainActor
final class MusicAccountStore {
    private enum HomeRecommendationCacheEntry {
        case loaded(
            accountID: String,
            sessionVersion: UInt64,
            recommendations: MusicHomeRecommendations
        )
        case failed(accountID: String, sessionVersion: UInt64, message: String)

        var accountID: String {
            switch self {
            case .loaded(let accountID, _, _), .failed(let accountID, _, _):
                accountID
            }
        }

        var sessionVersion: UInt64 {
            switch self {
            case .loaded(_, let sessionVersion, _), .failed(_, let sessionVersion, _):
                sessionVersion
            }
        }
    }

    private struct HomeRecommendationLoad {
        let id: UUID
        let accountID: String
        let sessionVersion: UInt64
        let task: Task<MusicHomeRecommendations, Error>
    }

    private(set) var accounts: [CatalogSource: MusicSourceAccount] = [:]
    private(set) var accountSessionVersions: [CatalogSource: UInt64] = [:]
    private(set) var isBootstrapping = false
    private(set) var hasBootstrapped = false
    private(set) var isSynchronizing = false
    private(set) var synchronizationErrors: [CatalogSource: String] = [:]
    var pendingLoginSource: CatalogSource?

    @ObservationIgnored private let registry: MusicSourceRegistry
    @ObservationIgnored private var sessionEventTask: Task<Void, Never>?
    @ObservationIgnored private var loginAttempts: [CatalogSource: String] = [:]
    @ObservationIgnored private var signingOutSources: Set<CatalogSource> = []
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
                self?.advanceAccountSession(for: source)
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

    func sessionVersion(for source: CatalogSource) -> UInt64 {
        accountSessionVersions[source, default: 0]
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
                advanceAccountSession(for: source)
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
        let attempt = UUID().uuidString
        loginAttempts[source] = attempt
        do {
            let ticket = try await service.beginQRCodeLogin(method: method)
            try Task.checkCancellation()
            guard loginAttempts[source] == attempt else { throw CancellationError() }
            loginAttempts[source] = ticket.id
            return ticket
        } catch {
            if loginAttempts[source] == attempt { loginAttempts[source] = nil }
            throw error
        }
    }

    func cancelQRCodeLogin(for source: CatalogSource) {
        loginAttempts[source] = nil
    }

    func pollQRCodeLogin(_ ticket: MusicLoginTicket) async throws -> MusicLoginState {
        guard let service = registry.accountService(for: ticket.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        let state = try await service.pollQRCodeLogin(ticket)
        if case .authenticated(let account) = state {
            try Task.checkCancellation()
            guard loginAttempts[ticket.source] == ticket.id else { throw CancellationError() }
            let version = sessionVersion(for: ticket.source)
            do {
                try await KeychainSessionStore.shared.publishLogin(for: ticket.source)
                synchronizationErrors[ticket.source] = nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // QR login remains available even when iCloud cannot be used.
                synchronizationErrors[ticket.source] = error.localizedDescription
            }
            guard sessionVersion(for: ticket.source) == version,
                  loginAttempts[ticket.source] == ticket.id else { throw CancellationError() }
            loginAttempts[ticket.source] = nil
            invalidateHomeRecommendations(for: account.source)
            accounts[account.source] = account
            advanceAccountSession(for: account.source)
        }
        return state
    }

    /// Re-read on foreground entry and periodically while the app is active. Keychain
    /// synchronization is eventual and has no reliable "download now" operation.
    func synchronizeAccounts() async {
        guard hasBootstrapped, !isSynchronizing else { return }
        isSynchronizing = true
        defer { isSynchronizing = false }
        for source in supportedSources {
            guard !Task.isCancelled else { return }
            do {
                try await synchronizeAccount(for: source)
                synchronizationErrors[source] = nil
            } catch is CancellationError {
                continue
            } catch {
                synchronizationErrors[source] = error.localizedDescription
            }
        }
    }

    func restoreFromICloud(for source: CatalogSource) async throws -> Bool {
        guard loginAttempts[source] == nil, !signingOutSources.contains(source) else {
            throw CancellationError()
        }
        try await KeychainSessionStore.shared.resumeSynchronization(for: source)
        try await synchronizeAccount(for: source)
        synchronizationErrors[source] = nil
        return accounts[source] != nil
    }

    private func synchronizeAccount(for source: CatalogSource) async throws {
        guard loginAttempts[source] == nil, !signingOutSources.contains(source),
              let service = registry.accountService(for: source) else { return }
        var version = sessionVersion(for: source)
        let changed = try await service.reloadStoredSession()
        guard version == sessionVersion(for: source), loginAttempts[source] == nil,
              !signingOutSources.contains(source) else { throw CancellationError() }
        if changed {
            invalidateHomeRecommendations(for: source)
            accounts[source] = nil
            advanceAccountSession(for: source)
            version = sessionVersion(for: source)
        }
        try Task.checkCancellation()
        guard changed || accounts[source] == nil else { return }
        let account = await service.restoreAccount()
        try Task.checkCancellation()
        guard version == sessionVersion(for: source), loginAttempts[source] == nil,
              !signingOutSources.contains(source) else { throw CancellationError() }
        if let account {
            accounts[source] = account
            advanceAccountSession(for: source)
        }
    }

    func refreshAccount(for source: CatalogSource) async throws {
        let current = try currentAccount(for: source)
        guard let service = registry.accountService(for: source) else {
            throw MusicServiceError.sourceUnavailable
        }
        guard let refreshed = await service.restoreAccount() else {
            throw MusicServiceError.requestFailed("未能更新\(source.displayName)账号资料")
        }
        guard accounts[source] == current else {
            throw CancellationError()
        }
        guard refreshed.source == source else {
            throw MusicServiceError.invalidResponse
        }

        if refreshed.id != current.id {
            invalidateHomeRecommendations(for: source)
            advanceAccountSession(for: source)
        }
        accounts[source] = refreshed
    }

    func homeRecommendations(
        for source: CatalogSource,
        forceRefresh: Bool = false
    ) async throws -> MusicHomeRecommendations {
        let account = try currentAccount(for: source)
        let sessionVersion = sessionVersion(for: source)
        guard let service = registry.homeRecommendationService(for: source),
              service.source == source else {
            throw MusicServiceError.sourceUnavailable
        }

        if forceRefresh {
            invalidateHomeRecommendations(for: source)
        } else if let cached = homeRecommendationCache[source],
                  cached.accountID == account.id,
                  cached.sessionVersion == sessionVersion {
            switch cached {
            case .loaded(_, _, let recommendations):
                return recommendations
            case .failed(_, _, let message):
                throw MusicServiceError.requestFailed(message)
            }
        } else if let load = homeRecommendationLoads[source],
                  load.accountID == account.id,
                  load.sessionVersion == sessionVersion {
            let recommendations = try await load.task.value
            try validateHomeRecommendations(
                recommendations,
                source: source,
                account: account,
                sessionVersion: sessionVersion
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
            sessionVersion: sessionVersion,
            task: task
        )

        do {
            let recommendations = try await task.value
            try validateHomeRecommendations(
                recommendations,
                source: source,
                account: account,
                sessionVersion: sessionVersion
            )
            guard homeRecommendationLoads[source]?.id == loadID else {
                throw CancellationError()
            }
            homeRecommendationCache[source] = .loaded(
                accountID: account.id,
                sessionVersion: sessionVersion,
                recommendations: recommendations
            )
            finishHomeRecommendationLoad(source: source, id: loadID)
            return recommendations
        } catch {
            guard homeRecommendationLoads[source]?.id == loadID else {
                throw CancellationError()
            }
            finishHomeRecommendationLoad(source: source, id: loadID)
            guard !(error is CancellationError),
                  accounts[source] == account,
                  self.sessionVersion(for: source) == sessionVersion else {
                throw CancellationError()
            }
            homeRecommendationCache[source] = .failed(
                accountID: account.id,
                sessionVersion: sessionVersion,
                message: error.localizedDescription
            )
            throw error
        }
    }

    func playlistTracks(
        for playlist: MusicPlaylistSnapshot
    ) async throws -> [MusicTrackSnapshot] {
        let account = try currentAccount(for: playlist.source)
        let sessionVersion = sessionVersion(for: playlist.source)
        guard playlist.ownerAccountID == account.userID else {
            throw MusicServiceError.requestFailed("该推荐歌单不属于当前登录账号")
        }
        guard let service = registry.accountPlaylistService(for: playlist.source),
              service.source == playlist.source else {
            throw MusicServiceError.sourceUnavailable
        }

        let tracks = try await service.playlistTracks(id: playlist.externalID)
        guard accounts[playlist.source] == account,
              self.sessionVersion(for: playlist.source) == sessionVersion else {
            throw CancellationError()
        }
        guard tracks.allSatisfy({ $0.source == playlist.source }) else {
            throw MusicServiceError.invalidResponse
        }
        return tracks
    }

    func radioSections(
        for source: CatalogSource
    ) async throws -> [MusicRadioSectionSnapshot] {
        let account = accounts[source]
        let sessionVersion = sessionVersion(for: source)
        guard account?.source == source || account == nil else {
            throw MusicServiceError.invalidResponse
        }
        guard let service = registry.radioService(for: source),
              service.source == source else {
            throw MusicServiceError.sourceUnavailable
        }

        let sections = try await service.radioSections(for: account)
        try Task.checkCancellation()
        guard accounts[source] == account,
              self.sessionVersion(for: source) == sessionVersion else {
            throw CancellationError()
        }
        guard sections.allSatisfy({ section in
            section.source == source
                && section.radios.allSatisfy { $0.source == source }
        }) else {
            throw MusicServiceError.invalidResponse
        }
        return sections
    }

    func radioTracks(
        for station: MusicRadioStationSnapshot
    ) async throws -> [MusicTrackSnapshot] {
        let source = station.source
        let account = accounts[source]
        let sessionVersion = sessionVersion(for: source)
        guard account?.source == source || account == nil else {
            throw MusicServiceError.invalidResponse
        }
        guard let service = registry.radioService(for: source),
              service.source == source else {
            throw MusicServiceError.sourceUnavailable
        }

        let tracks = try await service.radioTracks(for: station, account: account)
        try Task.checkCancellation()
        guard accounts[source] == account,
              self.sessionVersion(for: source) == sessionVersion else {
            throw CancellationError()
        }
        guard tracks.allSatisfy({ $0.source == source }) else {
            throw MusicServiceError.invalidResponse
        }
        return tracks
    }

    func logout(_ source: CatalogSource) async {
        do {
            try await logout(source, scope: .thisDevice)
        } catch {
            synchronizationErrors[source] = error.localizedDescription
        }
    }

    func logout(_ source: CatalogSource, scope: MusicAccountLogoutScope) async throws {
        guard let service = registry.accountService(for: source) else { return }
        guard signingOutSources.insert(source).inserted else { return }
        defer { signingOutSources.remove(source) }
        loginAttempts[source] = nil
        advanceAccountSession(for: source)
        try await service.logout(scope: scope)
        synchronizationErrors[source] = nil
        invalidateHomeRecommendations(for: source)
        accounts[source] = nil
        advanceAccountSession(for: source)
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
        account: MusicSourceAccount,
        sessionVersion: UInt64
    ) throws {
        guard accounts[source] == account,
              self.sessionVersion(for: source) == sessionVersion else {
            throw CancellationError()
        }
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

    private func advanceAccountSession(for source: CatalogSource) {
        accountSessionVersions[source, default: 0] &+= 1
    }
}
