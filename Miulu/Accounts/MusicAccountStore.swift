import Foundation
import Observation

@Observable
@MainActor
final class MusicAccountStore {
    struct PlaylistSynchronizationIdentity: Equatable {
        struct Session: Equatable {
            let source: CatalogSource
            let accountID: String?
            let version: UInt64
        }
        let hasBootstrapped: Bool
        let sessions: [Session]
    }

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

    private struct AccountRestoreLoad {
        let id: UUID
        let sessionVersion: UInt64
        let task: Task<MusicSourceAccount?, Error>
    }

    private struct AccountSynchronizationLoad {
        let id: UUID
        let restoresFromICloud: Bool
        let task: Task<Void, Error>
    }

    private(set) var accounts: [CatalogSource: MusicSourceAccount] = [:]
    private(set) var accountSessionVersions: [CatalogSource: UInt64] = [:]
    private(set) var isBootstrapping = false
    private(set) var hasBootstrapped = false
    private(set) var isSynchronizing = false
    private(set) var synchronizationErrors: [CatalogSource: String] = [:]
    var pendingLoginSource: CatalogSource?

    @ObservationIgnored private let registry: MusicSourceRegistry
    @ObservationIgnored private let libraryCommitAuthority = LibraryCommitAuthority()
    private static let libraryRosterScope = "elk-library-account-roster"
    @ObservationIgnored private var sessionEventTask: Task<Void, Never>?
    @ObservationIgnored private var loginAttempts: [CatalogSource: String] = [:]
    @ObservationIgnored private var signingOutSources: Set<CatalogSource> = []
    @ObservationIgnored private var bootstrapTask: Task<Void, Never>?
    @ObservationIgnored private var synchronizationTask: Task<Void, Never>?
    @ObservationIgnored private var accountRestoreLoads: [CatalogSource: AccountRestoreLoad] = [:]
    @ObservationIgnored private var accountSynchronizationLoads: [CatalogSource: AccountSynchronizationLoad] = [:]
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
                self?.cancelAccountLoads(for: source)
                self?.invalidateHomeRecommendations(for: source)
                self?.accounts[source] = nil
                self?.advanceAccountSession(for: source)
            }
        }
    }

    var supportedSources: [CatalogSource] { registry.accountSources }

    var loggedInSources: [CatalogSource] {
        registry.libraryAccountSources.filter { accounts[$0] != nil }
    }

    var activeAccounts: [MusicSourceAccount] {
        loggedInSources.compactMap { accounts[$0] }
    }

    var playlistSynchronizationIdentity: PlaylistSynchronizationIdentity {
        .init(hasBootstrapped: hasBootstrapped, sessions: registry.libraryAccountSources.map {
            .init(source: $0, accountID: accounts[$0]?.id, version: sessionVersion(for: $0))
        })
    }

    var primaryAccount: MusicSourceAccount? {
        activeAccounts.first
    }

    func account(for source: CatalogSource) -> MusicSourceAccount? {
        registry.libraryAccountSources.contains(source) ? accounts[source] : nil
    }

    /// Writes must not start against a displayed account while a login or
    /// logout is replacing its authenticated session.
    func playlistMutationAccount(for source: CatalogSource) -> MusicSourceAccount? {
        guard registry.libraryAccountSources.contains(source),
              loginAttempts[source] == nil, !signingOutSources.contains(source) else { return nil }
        return accounts[source]
    }

    /// Disabling an experiment revokes pending library commits without logging
    /// out of the system account. Re-enabling restores existing permission only.
    func sourceAvailabilityDidChange(for source: CatalogSource) {
        cancelAccountLoads(for: source)
        invalidateHomeRecommendations(for: source)
        accounts[source] = nil
        synchronizationErrors[source] = nil
        advanceAccountSession(for: source)
        if registry.systemAccountService(for: source) != nil {
            Task { await refreshSystemAccount(for: source) }
        }
    }

    func sessionVersion(for source: CatalogSource) -> UInt64 {
        accountSessionVersions[source, default: 0]
    }

    func libraryCommitTicket(for source: CatalogSource, accountID: String, version: UInt64) -> LibraryCommitTicket? {
        guard playlistMutationAccount(for: source)?.id == accountID,
              sessionVersion(for: source) == version else { return nil }
        return libraryCommitAuthority.ticket(for: source.rawValue)
    }

    /// A header transaction can replace several accounts' playlists, including
    /// the empty roster after logout. Any account-session change revokes this
    /// one authority before a pending transaction can enter its final save.
    func libraryRosterCommitTicket() -> LibraryCommitTicket {
        libraryCommitAuthority.ticket(for: Self.libraryRosterScope)
    }

    private func waitForLibraryWrites(for source: CatalogSource) async {
        await libraryCommitAuthority.waitForWrites(for: source.rawValue)
        await libraryCommitAuthority.waitForWrites(for: Self.libraryRosterScope)
    }

    func requestLogin(for source: CatalogSource) {
        guard accounts[source] == nil, registry.accountService(for: source) != nil else { return }
        pendingLoginSource = source
    }

    /// Check existing local/cloud credentials before replacing a session with QR login.
    /// Cloud availability must never prevent a fresh, device-local login.
    func prepareForLogin(for source: CatalogSource) async throws -> MusicSourceAccount? {
        try Task.checkCancellation()
        if let account = accounts[source] { return account }
        await bootstrap()
        try Task.checkCancellation()
        if let account = accounts[source] { return account }
        await synchronizeAccountAndRecordError(for: source)
        try Task.checkCancellation()
        return accounts[source]
    }

    func bootstrap() async {
        if let bootstrapTask {
            await bootstrapTask.value
            return
        }
        guard !hasBootstrapped else { return }
        isBootstrapping = true
        // The store owns this work. Cancelling one view must not cancel another
        // caller waiting for the same restored accounts.
        let task = Task {
            await withTaskGroup(of: Void.self) { group in
                for source in registry.libraryAccountSources {
                    group.addTask { await self.bootstrapAccount(for: source) }
                }
            }
            isBootstrapping = false
            hasBootstrapped = !Task.isCancelled
            bootstrapTask = nil
        }
        bootstrapTask = task
        await task.value
    }

    private func bootstrapAccount(for source: CatalogSource) async {
        let version = sessionVersion(for: source)
        do {
            if let account = try await restoredAccount(for: source, sessionVersion: version) {
                accounts[source] = account
                advanceAccountSession(for: source)
            }
        } catch {
            if !(error is CancellationError) { synchronizationErrors[source] = error.localizedDescription }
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
        guard !signingOutSources.contains(source) else { throw CancellationError() }
        cancelAccountLoads(for: source)
        advanceAccountSession(for: source)
        let attempt = UUID().uuidString
        loginAttempts[source] = attempt
        do {
            let ticket = try await service.beginQRCodeLogin(method: method)
            try Task.checkCancellation()
            guard loginAttempts[source] == attempt else { throw CancellationError() }
            loginAttempts[source] = ticket.id
            return ticket
        } catch {
            if loginAttempts[source] == attempt {
                loginAttempts[source] = nil
                advanceAccountSession(for: source)
            }
            throw error
        }
    }

    func cancelQRCodeLogin(for source: CatalogSource) {
        guard loginAttempts[source] != nil else { return }
        loginAttempts[source] = nil
        advanceAccountSession(for: source)
    }

    func pollQRCodeLogin(_ ticket: MusicLoginTicket) async throws -> MusicLoginState {
        guard let service = registry.accountService(for: ticket.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        let state = try await service.pollQRCodeLogin(ticket)
        if case .authenticated(let account) = state {
            guard account.source == ticket.source else { throw MusicServiceError.invalidResponse }
            try Task.checkCancellation()
            guard loginAttempts[ticket.source] == ticket.id else { throw CancellationError() }
            let version = sessionVersion(for: ticket.source)
            do {
                let storageRevision = await KeychainSessionStore.shared.currentMutationRevision(for: ticket.source)
                guard sessionVersion(for: ticket.source) == version,
                      loginAttempts[ticket.source] == ticket.id,
                      !signingOutSources.contains(ticket.source) else { throw CancellationError() }
                try await KeychainSessionStore.shared.publishLogin(
                    for: ticket.source, expectedMutationRevision: storageRevision
                )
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
        if let synchronizationTask {
            await synchronizationTask.value
            return
        }
        guard hasBootstrapped else { return }
        isSynchronizing = true
        let task = Task {
            await withTaskGroup(of: Void.self) { group in
                for source in registry.libraryAccountSources {
                    group.addTask { await self.synchronizeAccountAndRecordError(for: source) }
                }
            }
            isSynchronizing = false
            synchronizationTask = nil
        }
        synchronizationTask = task
        await task.value
    }

    private func synchronizeAccountAndRecordError(for source: CatalogSource) async {
        do {
            try await synchronizeAccount(for: source)
            synchronizationErrors[source] = nil
        } catch is CancellationError {
            return
        } catch {
            synchronizationErrors[source] = error.localizedDescription
        }
    }

    func restoreFromICloud(for source: CatalogSource) async throws -> Bool {
        try await synchronizeAccount(for: source, restoringFromICloud: true)
        synchronizationErrors[source] = nil
        return accounts[source] != nil
    }

    private func synchronizeAccount(for source: CatalogSource, restoringFromICloud: Bool = false) async throws {
        guard loginAttempts[source] == nil, !signingOutSources.contains(source) else {
            throw CancellationError()
        }
        if let load = accountSynchronizationLoads[source] {
            let version = sessionVersion(for: source)
            try await load.task.value
            try Task.checkCancellation()
            if restoringFromICloud, !load.restoresFromICloud {
                // The earlier check may have observed the device-local logout
                // marker. Explicit restore must re-enable import and then check
                // again, rather than reuse that pre-restore result.
                try validateAccountOperation(for: source, sessionVersion: version)
                try await synchronizeAccount(for: source, restoringFromICloud: true)
            }
            return
        }
        let id = UUID()
        let task = Task {
            defer {
                if accountSynchronizationLoads[source]?.id == id {
                    accountSynchronizationLoads[source] = nil
                }
            }
            try await performAccountSynchronization(for: source, restoringFromICloud: restoringFromICloud)
        }
        accountSynchronizationLoads[source] = AccountSynchronizationLoad(
            id: id, restoresFromICloud: restoringFromICloud, task: task
        )
        try await task.value
        try Task.checkCancellation()
    }

    private func performAccountSynchronization(for source: CatalogSource, restoringFromICloud: Bool) async throws {
        if registry.systemAccountService(for: source) != nil {
            let version = sessionVersion(for: source)
            let account = try await restoredAccount(for: source, sessionVersion: version)
            if account != accounts[source] {
                invalidateHomeRecommendations(for: source)
                advanceAccountSession(for: source)
                accounts[source] = account
            }
            return
        }
        guard loginAttempts[source] == nil, !signingOutSources.contains(source),
              let service = registry.accountService(for: source) else { throw CancellationError() }
        var version = sessionVersion(for: source)
        if restoringFromICloud {
            let storageRevision = await KeychainSessionStore.shared.currentMutationRevision(for: source)
            try validateAccountOperation(for: source, sessionVersion: version)
            try await KeychainSessionStore.shared.resumeSynchronization(
                for: source, expectedMutationRevision: storageRevision
            )
            try validateAccountOperation(for: source, sessionVersion: version)
        }
        let changed = try await service.reloadStoredSession()
        try validateAccountOperation(for: source, sessionVersion: version)
        if changed {
            invalidateHomeRecommendations(for: source)
            accounts[source] = nil
            advanceAccountSession(for: source)
            version = sessionVersion(for: source)
        }
        try Task.checkCancellation()
        guard changed || accounts[source] == nil else { return }
        let account = try await restoredAccount(for: source, sessionVersion: version)
        if let account {
            accounts[source] = account
            advanceAccountSession(for: source)
        }
    }

    func refreshAccount(for source: CatalogSource) async throws {
        let current = try currentAccount(for: source)
        let version = sessionVersion(for: source)
        guard let refreshed = try await restoredAccount(for: source, sessionVersion: version) else {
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

    /// An explicit refresh also invalidates the library's automatic header cache.
    func refreshSystemAccount(for source: CatalogSource) async {
        guard registry.systemAccountService(for: source) != nil else { return }
        await bootstrap()
        await synchronizeAccountAndRecordError(for: source)
        if synchronizationErrors[source] == nil, accounts[source] != nil { advanceAccountSession(for: source) }
    }

    private func restoredAccount(for source: CatalogSource, sessionVersion version: UInt64) async throws -> MusicSourceAccount? {
        try validateAccountOperation(for: source, sessionVersion: version)
        let service = registry.accountService(for: source)
        let systemService = registry.systemAccountService(for: source)
        guard service != nil || systemService != nil else {
            throw MusicServiceError.sourceUnavailable
        }
        let load: AccountRestoreLoad
        if let current = accountRestoreLoads[source], current.sessionVersion == version {
            load = current
        } else {
            accountRestoreLoads[source]?.task.cancel()
            load = AccountRestoreLoad(
                id: UUID(), sessionVersion: version, task: Task {
                    if let systemService { return try await systemService.restoreSystemAccount() }
                    return await service?.restoreAccount()
                }
            )
            accountRestoreLoads[source] = load
        }
        defer {
            if accountRestoreLoads[source]?.id == load.id { accountRestoreLoads[source] = nil }
        }
        let account = try await load.task.value
        try validateAccountOperation(for: source, sessionVersion: version)
        guard account == nil || account?.source == source else { throw MusicServiceError.invalidResponse }
        return account
    }

    private func validateAccountOperation(for source: CatalogSource, sessionVersion version: UInt64) throws {
        try Task.checkCancellation()
        guard registry.libraryAccountSources.contains(source),
              sessionVersion(for: source) == version, loginAttempts[source] == nil,
              !signingOutSources.contains(source) else { throw CancellationError() }
    }

    private func cancelAccountLoads(for source: CatalogSource) {
        accountRestoreLoads.removeValue(forKey: source)?.task.cancel()
        accountSynchronizationLoads.removeValue(forKey: source)?.task.cancel()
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

        let tracks = try await service.playlistTracks(id: playlist.externalID, ownerAccountID: account.id)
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
        defer {
            signingOutSources.remove(source)
            // Both successful and failed logout make eligibility observable;
            // the displayed account can remain identical after a failure.
            advanceAccountSession(for: source)
        }
        cancelAccountLoads(for: source)
        loginAttempts[source] = nil
        advanceAccountSession(for: source)
        do {
            try await service.logout(scope: scope)
        } catch {
            await waitForLibraryWrites(for: source)
            throw error
        }
        // A commit admitted before revocation cannot be undone by logout.
        // Await its database/UI handoff without occupying the main thread.
        await waitForLibraryWrites(for: source)
        synchronizationErrors[source] = nil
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
        libraryCommitAuthority.revoke(for: source.rawValue)
        libraryCommitAuthority.revoke(for: Self.libraryRosterScope)
        accountSessionVersions[source, default: 0] &+= 1
    }
}
