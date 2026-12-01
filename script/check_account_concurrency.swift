import Foundation

// Deliberately replaces the system-backed store: no real Keychain, iCloud,
// account, or network is reachable from this concurrency probe.
actor KeychainSessionStore {
    static let shared = KeychainSessionStore()
    private var resumes: [CatalogSource: Int] = [:]
    func currentMutationRevision(for source: CatalogSource) -> UInt64 { 0 }
    func resumeCount(for source: CatalogSource) -> Int { resumes[source, default: 0] }
    func publishLogin(for source: CatalogSource, expectedMutationRevision: UInt64? = nil) throws {}
    func resumeSynchronization(for source: CatalogSource, expectedMutationRevision: UInt64? = nil) throws {
        resumes[source, default: 0] += 1
    }
}

actor ProbeGate {
    private var open = false
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private(set) var entries = 0

    func wait() async {
        entries += 1
        if open { return }
        await withCheckedContinuation { continuations.append($0) }
    }

    func release() {
        open = true
        let waiting = continuations
        continuations = []
        waiting.forEach { $0.resume() }
    }
}

actor FixtureAccountSource: MusicCatalogSourceService, MusicAccountService {
    nonisolated let source: CatalogSource
    nonisolated let supportedLoginMethods: [MusicLoginMethod] = [.serviceApp]
    private var account: MusicSourceAccount?
    private var restoreGate: ProbeGate?
    private var reloadGate: ProbeGate?
    private var logoutGate: ProbeGate?
    private var loginFails = false
    private var logoutFails = false
    private var changed = false
    private var cloudResumeBaseline: Int?
    private(set) var restoreCalls = 0
    private(set) var reloadCalls = 0
    private(set) var logoutExits = 0

    init(_ source: CatalogSource, restoreGate: ProbeGate? = nil) {
        self.source = source
        self.account = MusicSourceAccount(source: source, userID: "fixture", nickname: "Fixture", avatarURL: nil)
        self.restoreGate = restoreGate
    }

    func configure(restoreGate: ProbeGate? = nil, reloadGate: ProbeGate? = nil, changed: Bool = false) {
        self.restoreGate = restoreGate
        self.reloadGate = reloadGate
        self.changed = changed
    }
    func setAccount(_ value: MusicSourceAccount?) { account = value }
    func setLogoutGate(_ value: ProbeGate) { logoutGate = value }
    func setLoginFailure(_ value: Bool) { loginFails = value }
    func setLogoutFailure(_ value: Bool) { logoutFails = value }
    func revealAccountAfterCloudResume() async {
        account = nil
        cloudResumeBaseline = await KeychainSessionStore.shared.resumeCount(for: source)
    }
    func search(_ query: String, page: Int, limit: Int) -> [MusicTrackSnapshot] { [] }
    func restoreAccount() async -> MusicSourceAccount? {
        restoreCalls += 1
        let result = account
        // Intentionally returns even when cancelled, exercising the store's
        // generation checks rather than trusting cooperative provider work.
        await restoreGate?.wait()
        return result
    }
    func beginQRCodeLogin(method: MusicLoginMethod) throws -> MusicLoginTicket {
        if loginFails { throw MusicServiceError.invalidResponse }
        return MusicLoginTicket(source: source, method: method, token: UUID().uuidString, qrCode: .text("fixture"))
    }
    func pollQRCodeLogin(_ ticket: MusicLoginTicket) -> MusicLoginState {
        .authenticated(MusicSourceAccount(source: source, userID: "new-fixture", nickname: "New", avatarURL: nil))
    }
    func logout() async { try? await logout(scope: .thisDevice) }
    func logout(scope: MusicAccountLogoutScope) async throws {
        await logoutGate?.wait()
        logoutExits += 1
        if logoutFails { throw MusicServiceError.invalidResponse }
        account = nil
    }
    func reloadStoredSession() async throws -> Bool {
        reloadCalls += 1
        let resumeCount = await KeychainSessionStore.shared.resumeCount(for: source)
        await reloadGate?.wait()
        if let cloudResumeBaseline, resumeCount > cloudResumeBaseline {
            account = MusicSourceAccount(source: source, userID: "cloud-fixture", nickname: "Cloud", avatarURL: nil)
            return true
        }
        return changed
    }
}

actor FixtureSystemAccountSource: MusicCatalogSourceService, MusicSystemAccountService {
    nonisolated let source = CatalogSource.appleMusic
    private var user: String? = "one"
    private var fails = false
    private var restoreGate: ProbeGate?
    private(set) var restoreCalls = 0
    func setUser(_ value: String?) { user = value }
    func setFailure(_ value: Bool) { fails = value }
    func setRestoreGate(_ value: ProbeGate?) { restoreGate = value }
    func search(_ query: String, page: Int, limit: Int) -> [MusicTrackSnapshot] { [] }
    func restoreSystemAccount() async throws -> MusicSourceAccount? {
        restoreCalls += 1
        await restoreGate?.wait()
        if fails { throw MusicServiceError.transientNetwork("fixture network unavailable") }
        return user.map { MusicSourceAccount(source: source, userID: $0, nickname: "System Music", avatarURL: nil) }
    }
}

@main struct AccountConcurrencyProbe {
    @MainActor static var checks = 0
    @MainActor static func expect(_ condition: Bool, _ message: String) {
        FileHandle.standardOutput.write(Data("\(condition ? "PASS" : "FAIL"): \(message)\n".utf8))
        precondition(condition, message)
        checks += 1
    }
    static func entered(_ gate: ProbeGate) async throws {
        // Liveness bound only; actual concurrency assertions use held gates.
        let deadline = ContinuousClock.now + .seconds(60)
        while await gate.entries == 0 {
            precondition(ContinuousClock.now < deadline, "Provider operation never entered its explicit gate")
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    @MainActor static func store(_ services: [CatalogSource: FixtureAccountSource]) -> MusicAccountStore {
        MusicAccountStore(registry: MusicSourceRegistry(services: services.mapValues { $0 as any MusicCatalogSourceService }))
    }

    @MainActor static func loginPresentationAndRefresh() async throws {
        let account = MusicSourceAccount(source: .netease, userID: "qr", nickname: "QR", avatarURL: nil)
        func ticket(_ token: String) -> MusicLoginTicket {
            MusicLoginTicket(source: .netease, method: .serviceApp, token: token, qrCode: .text(token))
        }
        var issued = 0, polls = 0
        var visibleTickets: [String?] = []
        var states: [MusicLoginState] = []
        try await MusicQRCodeLoginFlow.authenticate(
            begin: { issued += 1; return ticket(String(issued)) },
            poll: { current in
                polls += 1
                if current.token == "1" {
                    return polls == 1 ? .scanned(nickname: "QR") : .expired
                }
                return .authenticated(account)
            },
            showTicket: { visibleTickets.append($0?.token) },
            showState: { states.append($0) },
            wait: {}
        )
        expect(issued == 2 && visibleTickets == [nil, "1", nil, "2"]
               && states.last == .authenticated(account),
               "expiry clears the old QR and automatically authenticates with a fresh ticket")

        issued = 0; polls = 0
        try await MusicQRCodeLoginFlow.authenticate(
            begin: { issued += 1; return ticket("network") },
            poll: { _ in
                polls += 1
                if polls < 3 { throw MusicServiceError.transientNetwork("fixture") }
                return .authenticated(account)
            },
            showTicket: { _ in }, showState: { _ in }, wait: {}
        )
        expect(issued == 1 && polls == 3, "temporary network failures keep the current QR ticket")

        polls = 0
        do {
            try await MusicQRCodeLoginFlow.authenticate(
                begin: { ticket("offline") },
                poll: { _ in polls += 1; throw MusicServiceError.transientNetwork("fixture") },
                showTicket: { _ in }, showState: { _ in }, wait: {}
            )
            preconditionFailure("Persistent network failure must reach retry UI")
        } catch {
            expect(polls == 10, "persistent network failure stops after bounded retries")
        }

        issued = 0; visibleTickets = []
        do {
            try await MusicQRCodeLoginFlow.authenticate(
                begin: {
                    issued += 1
                    if issued == 2 { throw MusicServiceError.invalidResponse }
                    return ticket("expired")
                },
                poll: { _ in .expired },
                showTicket: { visibleTickets.append($0?.token) }, showState: { _ in }, wait: {}
            )
            preconditionFailure("Replacement failure must reach retry UI")
        } catch {
            expect(issued == 2 && visibleTickets == [nil, "expired", nil],
                   "failed automatic refresh leaves no stale QR and propagates a retryable error")
        }

        let gate = ProbeGate()
        var displayedAfterCancellation = false
        let cancelledFlow = Task { @MainActor in
            try await MusicQRCodeLoginFlow.authenticate(
                begin: { await gate.wait(); return ticket("cancelled") },
                poll: { _ in preconditionFailure("Cancelled login must not poll") },
                showTicket: { if $0 != nil { displayedAfterCancellation = true } },
                showState: { _ in }, wait: {}
            )
        }
        try await entered(gate)
        cancelledFlow.cancel()
        await gate.release()
        do {
            try await cancelledFlow.value
            preconditionFailure("Cancelled flow must throw cancellation")
        } catch is CancellationError {
            expect(!displayedAfterCancellation, "closing or changing login method rejects an in-flight QR result")
        }

        let technical = MusicLoginErrorPresentation.message(for:
            MusicServiceError.requestFailed("A required entitlement is not present. provider detail"))
        expect(!technical.contains("entitlement") && !technical.contains("provider detail"),
               "login errors do not expose raw platform or provider diagnostics")
        expect(MusicLoginErrorPresentation.message(for: URLError(.notConnectedToInternet)).contains("网络"),
               "network failures explain a useful recovery action")
    }

    @MainActor static func experimentAccountAvailability() async throws {
        let suite = "miulu-account-experiments-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let experiments = MusicExperimentStore(defaults: defaults)
        let access = experiments.access
        let system = FixtureSystemAccountSource()
        let registry = MusicSourceRegistry(services: [.appleMusic: system],
            isSourceEnabled: { _ in access.isEnabled(.appleMusic) })
        let accounts = MusicAccountStore(registry: registry)
        experiments.onChange = { _ in accounts.sourceAvailabilityDidChange(for: .appleMusic) }
        await accounts.bootstrap()
        let closedCalls = await system.restoreCalls
        expect(accounts.activeAccounts.isEmpty && closedCalls == 0, "closed Labs never restores an Apple account")
        experiments.setEnabled(true, for: .appleMusic)
        await accounts.refreshSystemAccount(for: .appleMusic)
        expect(accounts.loggedInSources == [.appleMusic], "enabling Labs restores the system account into the shared roster")
        let account = accounts.account(for: .appleMusic)!
        let ticket = accounts.libraryCommitTicket(for: .appleMusic, accountID: account.id,
            version: accounts.sessionVersion(for: .appleMusic))!
        let rosterTicket = accounts.libraryRosterCommitTicket()
        let gate = ProbeGate()
        await system.setRestoreGate(gate)
        let pending = Task { await accounts.refreshSystemAccount(for: .appleMusic) }
        for _ in 0..<200 {
            if await gate.entries > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let entered = await gate.entries
        precondition(entered > 0)
        experiments.setEnabled(false, for: .appleMusic)
        expect(accounts.loggedInSources.isEmpty && accounts.account(for: .appleMusic) == nil
               && accounts.playlistMutationAccount(for: .appleMusic) == nil,
               "closing Labs immediately hides account and prevents playlist mutations")
        expect((try? ticket.checkActive()) == nil && (try? rosterTicket.checkActive()) == nil,
               "closing Labs revokes source and roster write authority")
        ticket.finish(); rosterTicket.finish()
        await gate.release()
        await pending.value
        expect(accounts.activeAccounts.isEmpty && accounts.synchronizationErrors[.appleMusic] == nil,
               "late system-account restoration cannot re-open disabled Labs")
        await system.setRestoreGate(nil)
        experiments.setEnabled(true, for: .appleMusic)
        await accounts.refreshSystemAccount(for: .appleMusic)
        expect(accounts.account(for: .appleMusic)?.userID == "one",
               "re-enabling Labs retains the existing system account without logging it out")
    }

    @MainActor static func main() async throws {
        try await experimentAccountAvailability()
        let system = FixtureSystemAccountSource()
        let nativeRegistry = MusicSourceRegistry(services: [.appleMusic: system])
        let nativeAccounts = MusicAccountStore(registry: nativeRegistry)
        await nativeAccounts.bootstrap()
        expect(nativeAccounts.supportedSources.isEmpty && nativeAccounts.loggedInSources == [.appleMusic]
               && nativeAccounts.activeAccounts.count == 1 && nativeRegistry.accountService(for: .appleMusic) == nil,
               "system account participates in library sync without QR or Keychain account flows")
        let nativeVersion = nativeAccounts.sessionVersion(for: .appleMusic)
        let oldTicket = nativeAccounts.libraryCommitTicket(for: .appleMusic, accountID: "appleMusic:one", version: nativeVersion)
        await system.setFailure(true)
        await nativeAccounts.synchronizeAccounts()
        expect(nativeAccounts.account(for: .appleMusic)?.userID == "one"
               && nativeAccounts.synchronizationErrors[.appleMusic] != nil,
               "temporary system-account failures preserve cached account and report the error")
        await system.setFailure(false)
        await nativeAccounts.refreshSystemAccount(for: .appleMusic)
        expect(nativeAccounts.sessionVersion(for: .appleMusic) > nativeVersion
               && nativeAccounts.synchronizationErrors[.appleMusic] == nil,
               "explicit system refresh invalidates the shared playlist header cache")
        if let oldTicket {
            expect((try? oldTicket.checkActive()) == nil, "system refresh revokes old library write authority")
            oldTicket.finish()
        }
        await system.setUser("two")
        await nativeAccounts.synchronizeAccounts()
        expect(nativeAccounts.account(for: .appleMusic)?.userID == "two", "system account switch updates the unified library roster")
        await system.setUser(nil)
        await nativeAccounts.synchronizeAccounts()
        expect(nativeAccounts.activeAccounts.isEmpty && nativeAccounts.loggedInSources.isEmpty,
               "revoked system access removes Apple from the library roster")
        try await loginPresentationAndRefresh()
        try await rosterTicketBoundaries()
        let qqGate = ProbeGate(), neteaseGate = ProbeGate()
        let qq = FixtureAccountSource(.qq, restoreGate: qqGate)
        let netease = FixtureAccountSource(.netease, restoreGate: neteaseGate)
        let accounts = store([.qq: qq, .netease: netease])
        let first = Task { await accounts.bootstrap() }
        try await entered(qqGate)
        try await entered(neteaseGate)
        var secondReturned = false
        let second = Task { await accounts.bootstrap(); secondReturned = true }
        try await Task.sleep(for: .milliseconds(20))
        expect(!secondReturned && !accounts.hasBootstrapped, "a second bootstrap waits for the shared restoration")
        first.cancel()
        await neteaseGate.release()
        let fastProviderDeadline = ContinuousClock.now + .seconds(60)
        while accounts.account(for: .netease) == nil {
            precondition(ContinuousClock.now < fastProviderDeadline, "Released fast provider never published")
            try await Task.sleep(for: .milliseconds(5))
        }
        expect(accounts.account(for: .netease) != nil && accounts.account(for: .qq) == nil,
               "a fast provider becomes available before the slow provider completes")
        await qqGate.release()
        await first.value
        await second.value
        expect(accounts.hasBootstrapped && accounts.activeAccounts.count == 2,
               "cancelling one waiter preserves the shared bootstrap and other waiters")
        let qqRestores = await qq.restoreCalls, neteaseRestores = await netease.restoreCalls
        expect(qqRestores == 1 && neteaseRestores == 1, "concurrent bootstrap performs one restore per provider")

        accounts.requestLogin(for: .netease)
        expect(accounts.pendingLoginSource == nil, "an already logged-in account never requests the login sheet")
        let prepared = try await accounts.prepareForLogin(for: .netease)
        let reloads = await netease.reloadCalls
        expect(prepared == accounts.account(for: .netease) && reloads == 0,
               "login preparation preserves an existing account without replacing its session")

        let lateSource = FixtureAccountSource(.qq)
        await lateSource.setAccount(nil)
        let lateStore = store([.qq: lateSource])
        await lateStore.bootstrap()
        let synced = MusicSourceAccount(source: .qq, userID: "synced", nickname: "Synced", avatarURL: nil)
        await lateSource.setAccount(synced)
        await lateSource.configure(changed: true)
        let preparedSyncedAccount = try await lateStore.prepareForLogin(for: .qq)
        expect(preparedSyncedAccount == synced, "login preparation automatically detects a newly synchronized account")

        let transitionSource = FixtureAccountSource(.qq)
        let transitionStore = store([.qq: transitionSource])
        let beforeBootstrapIdentity = transitionStore.playlistSynchronizationIdentity
        await transitionStore.bootstrap()
        expect(beforeBootstrapIdentity != transitionStore.playlistSynchronizationIdentity,
               "bootstrap completion changes the playlist synchronization identity")
        expect(transitionStore.playlistMutationAccount(for: .qq)?.userID == "fixture",
               "restored active account is eligible for playlist operations")
        _ = try await transitionStore.beginQRCodeLogin(for: .qq, method: .serviceApp)
        expect(transitionStore.account(for: .qq)?.userID == "fixture"
               && transitionStore.playlistMutationAccount(for: .qq) == nil,
               "QR login preserves displayed account but suspends playlist operation eligibility")
        let duringQRIdentity = transitionStore.playlistSynchronizationIdentity
        transitionStore.cancelQRCodeLogin(for: .qq)
        expect(transitionStore.playlistMutationAccount(for: .qq)?.userID == "fixture"
               && transitionStore.playlistSynchronizationIdentity != duringQRIdentity,
               "cancelled QR login restores eligibility and retriggers playlist synchronization")
        let transitionTicket = try await transitionStore.beginQRCodeLogin(for: .qq, method: .serviceApp)
        _ = try await transitionStore.pollQRCodeLogin(transitionTicket)
        expect(transitionStore.playlistMutationAccount(for: .qq)?.userID == "new-fixture",
               "published login exposes only the newly authenticated playlist account")
        let authenticatedIdentity = transitionStore.playlistSynchronizationIdentity
        let previousAccount = transitionStore.account(for: .qq)
        let repeatedTicket = try await transitionStore.beginQRCodeLogin(for: .qq, method: .serviceApp)
        _ = try await transitionStore.pollQRCodeLogin(repeatedTicket)
        expect(transitionStore.account(for: .qq) == previousAccount
               && transitionStore.playlistSynchronizationIdentity != authenticatedIdentity,
               "same-id same-profile relogin still changes the playlist synchronization identity")
        let beforeFailedQR = transitionStore.playlistSynchronizationIdentity
        await transitionSource.setLoginFailure(true)
        do { _ = try await transitionStore.beginQRCodeLogin(for: .qq, method: .serviceApp); preconditionFailure("Expected QR failure") }
        catch MusicServiceError.invalidResponse { }
        expect(transitionStore.playlistMutationAccount(for: .qq)?.userID == "new-fixture"
               && transitionStore.playlistSynchronizationIdentity != beforeFailedQR,
               "failed QR startup restores eligibility with an observable synchronization generation")
        let transitionLogoutGate = ProbeGate()
        await transitionSource.setLogoutGate(transitionLogoutGate)
        let transitionLogout = Task { try await transitionStore.logout(.qq, scope: .thisDevice) }
        try await entered(transitionLogoutGate)
        expect(transitionStore.account(for: .qq)?.userID == "new-fixture"
               && transitionStore.playlistMutationAccount(for: .qq) == nil,
               "pending logout suspends playlist operation eligibility before provider completion")
        let duringLogoutIdentity = transitionStore.playlistSynchronizationIdentity
        await transitionLogoutGate.release()
        try await transitionLogout.value
        expect(transitionStore.playlistMutationAccount(for: .qq) == nil
               && transitionStore.playlistSynchronizationIdentity != duringLogoutIdentity,
               "completed logout exposes no playlist account and changes synchronization identity")

        let failingLogoutSource = FixtureAccountSource(.qq)
        let failingLogoutStore = store([.qq: failingLogoutSource])
        await failingLogoutStore.bootstrap()
        let failedLogoutGate = ProbeGate()
        await failingLogoutSource.setLogoutGate(failedLogoutGate)
        await failingLogoutSource.setLogoutFailure(true)
        let failedLogout = Task { try await failingLogoutStore.logout(.qq, scope: .thisDevice) }
        try await entered(failedLogoutGate)
        let failedLogoutIdentity = failingLogoutStore.playlistSynchronizationIdentity
        await failedLogoutGate.release()
        do { try await failedLogout.value; preconditionFailure("Expected logout failure") }
        catch MusicServiceError.invalidResponse { }
        expect(failingLogoutStore.playlistMutationAccount(for: .qq)?.userID == "fixture"
               && failingLogoutStore.playlistSynchronizationIdentity != failedLogoutIdentity,
               "failed logout restores existing-account eligibility and observable sync generation")

        let qqSyncGate = ProbeGate(), neteaseSyncGate = ProbeGate()
        await qq.configure(reloadGate: qqSyncGate)
        await netease.configure(reloadGate: neteaseSyncGate)
        let synchronization = Task { await accounts.synchronizeAccounts() }
        try await entered(qqSyncGate)
        try await entered(neteaseSyncGate)
        let secondSynchronization = Task { await accounts.synchronizeAccounts() }
        let manual = Task { try await accounts.restoreFromICloud(for: .qq) }
        try await Task.sleep(for: .milliseconds(20))
        await qqSyncGate.release()
        await neteaseSyncGate.release()
        await synchronization.value
        await secondSynchronization.value
        let restored = try await manual.value
        let qqReloads = await qq.reloadCalls, neteaseReloads = await netease.reloadCalls
        expect(restored && qqReloads == 2 && neteaseReloads == 1,
               "repeated foreground checks share reloads; explicit restore rechecks after enabling import")

        let lateCloudSource = FixtureAccountSource(.qq)
        await lateCloudSource.revealAccountAfterCloudResume()
        let lateCloudStore = store([.qq: lateCloudSource])
        await lateCloudStore.bootstrap()
        let lateCloudGate = ProbeGate()
        await lateCloudSource.configure(reloadGate: lateCloudGate)
        let resumesBefore = await KeychainSessionStore.shared.resumeCount(for: .qq)
        let oldCloudCheck = Task { await lateCloudStore.synchronizeAccounts() }
        try await entered(lateCloudGate)
        let manual1 = Task { try await lateCloudStore.restoreFromICloud(for: .qq) }
        let manual2 = Task { try await lateCloudStore.restoreFromICloud(for: .qq) }
        try await Task.sleep(for: .milliseconds(20))
        await lateCloudGate.release()
        await oldCloudCheck.value
        let manualResult1 = try await manual1.value, manualResult2 = try await manual2.value
        let resumesAfter = await KeychainSessionStore.shared.resumeCount(for: .qq)
        let lateCloudReloads = await lateCloudSource.reloadCalls
        expect(manualResult1 && manualResult2 && lateCloudStore.account(for: .qq)?.userID == "cloud-fixture",
               "manual restore imports the cloud account even when an older check saw local logout")
        expect(resumesAfter == resumesBefore + 1 && lateCloudReloads == 2,
               "concurrent manual restores share one follow-up after the older background check")

        let refreshGate = ProbeGate()
        await qq.configure(restoreGate: refreshGate)
        let refresh1 = Task { try await accounts.refreshAccount(for: .qq) }
        try await entered(refreshGate)
        let refresh2 = Task { try await accounts.refreshAccount(for: .qq) }
        try await Task.sleep(for: .milliseconds(20))
        await refreshGate.release()
        try await refresh1.value
        try await refresh2.value
        let refreshedCalls = await qq.restoreCalls
        expect(refreshedCalls == 2, "concurrent profile refreshes share one provider request")

        let logoutGate = ProbeGate()
        let logoutSource = FixtureAccountSource(.qq, restoreGate: logoutGate)
        let logoutStore = store([.qq: logoutSource])
        let startup = Task { await logoutStore.bootstrap() }
        try await entered(logoutGate)
        try await logoutStore.logout(.qq, scope: .thisDevice)
        await logoutGate.release()
        await startup.value
        expect(logoutStore.account(for: .qq) == nil, "late startup response cannot resurrect a logged-out account")

        let loginGate = ProbeGate()
        let loginSource = FixtureAccountSource(.qq, restoreGate: loginGate)
        let loginStore = store([.qq: loginSource])
        let oldStartup = Task { await loginStore.bootstrap() }
        try await entered(loginGate)
        let ticket = try await loginStore.beginQRCodeLogin(for: .qq, method: .serviceApp)
        _ = try await loginStore.pollQRCodeLogin(ticket)
        await loginGate.release()
        await oldStartup.value
        expect(loginStore.account(for: .qq)?.userID == "new-fixture",
               "late startup response cannot replace a newly authenticated account")

        let staleReload = ProbeGate()
        await qq.configure(reloadGate: staleReload, changed: true)
        await netease.configure()
        let staleSynchronization = Task { await accounts.synchronizeAccounts() }
        try await entered(staleReload)
        try await accounts.logout(.qq, scope: .thisDevice)
        await staleReload.release()
        await staleSynchronization.value
        expect(accounts.account(for: .qq) == nil, "late cloud reload cannot restore an account after logout")

        let mismatched = FixtureAccountSource(.qq)
        await mismatched.setAccount(MusicSourceAccount(source: .netease, userID: "wrong", nickname: "Wrong", avatarURL: nil))
        let isolated = store([.qq: mismatched])
        await isolated.bootstrap()
        expect(isolated.accounts.isEmpty, "a provider cannot publish another source's account")
        FileHandle.standardOutput.write(Data("Account concurrency checks passed: \(checks) assertions (real AccountStore/tickets; fixture providers and Keychain only).\n".utf8))
    }

    @MainActor static func rosterTicketBoundaries() async throws {
        let qq = FixtureAccountSource(.qq), netease = FixtureAccountSource(.netease)
        let value = store([.qq: qq, .netease: netease])
        await value.bootstrap()
        let active = value.libraryRosterCommitTicket()
        _ = try await value.beginQRCodeLogin(for: .netease, method: .serviceApp)
        do { try active.checkActive(); preconditionFailure("Other-source login did not revoke roster") }
        catch is CancellationError {}
        active.finish()
        expect(true, "any source session transition revokes the shared library-roster ticket before admission")

        let source = FixtureAccountSource(.qq), accounts = store([.qq: source])
        await accounts.bootstrap()
        let gate = ProbeGate()
        await source.setLogoutGate(gate)
        let admitted = accounts.libraryRosterCommitTicket()
        try admitted.admitCommit()
        var returned = false
        let logout = Task { @MainActor in try await accounts.logout(.qq, scope: .thisDevice); returned = true }
        try await entered(gate)
        await gate.release()
        let deadline = ContinuousClock.now + .seconds(60)
        while await source.logoutExits == 0 {
            precondition(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(1))
        }
        await Task.yield()
        expect(!returned && accounts.account(for: .qq) != nil,
               "logout awaits an admitted roster transaction's handoff after the provider has returned")
        admitted.finish(); try await logout.value
        expect(returned && accounts.account(for: .qq) == nil,
               "finishing roster handoff unblocks logout and removes the displayed account")

        let failingSource = FixtureAccountSource(.qq), failing = store([.qq: failingSource])
        await failing.bootstrap(); await failingSource.setLogoutFailure(true)
        let failureTicket = failing.libraryRosterCommitTicket(); try failureTicket.admitCommit()
        var failureReturned = false
        let failed = Task { @MainActor in
            do { try await failing.logout(.qq, scope: .thisDevice); preconditionFailure("Expected logout failure") }
            catch MusicServiceError.invalidResponse { failureReturned = true }
        }
        let failedLogoutDeadline = ContinuousClock.now + .seconds(60)
        while await failingSource.logoutExits == 0 {
            precondition(ContinuousClock.now < failedLogoutDeadline)
            try await Task.sleep(for: .milliseconds(1))
        }
        await Task.yield()
        expect(!failureReturned, "failed provider logout also waits for the admitted roster consistency boundary")
        failureTicket.finish(); try await failed.value
        expect(failureReturned && failing.account(for: .qq) != nil,
               "failed logout returns only after handoff and preserves the existing account")
    }
}
