import Foundation
import Observation

@Observable
@MainActor
final class MusicAccountStore {
    private(set) var accounts: [CatalogSource: MusicSourceAccount] = [:]
    private(set) var isBootstrapping = false
    private(set) var hasBootstrapped = false
    var pendingLoginSource: CatalogSource?

    @ObservationIgnored private let registry: MusicSourceRegistry
    @ObservationIgnored private var sessionEventTask: Task<Void, Never>?

    init(registry: MusicSourceRegistry) {
        self.registry = registry
        sessionEventTask = Task { [weak self] in
            let events = await MusicSessionEventBus.shared.events()
            for await source in events {
                guard !Task.isCancelled else { return }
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
            accounts[account.source] = account
        }
        return state
    }

    func logout(_ source: CatalogSource) async {
        guard let service = registry.accountService(for: source) else { return }
        await service.logout()
        accounts[source] = nil
        if pendingLoginSource == source {
            pendingLoginSource = nil
        }
    }
}
