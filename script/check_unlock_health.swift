import Foundation

nonisolated enum CatalogSource: String, Sendable { case mock, netease, qq, joox, spotify, appleMusic }
nonisolated struct Track {
    let source: CatalogSource
    let playbackID: String
    let name: String
    let artistNames: [String]
    let albumName: String
    let duration: TimeInterval
}
nonisolated struct CatalogLyricsRequest {
    let source: CatalogSource
    let lyricID: String?
    let playbackID: String
    let title = ""
    let artists: [String] = []
    let album = ""
    let duration: TimeInterval = 0
}

private actor Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    var entered = false
    func wait() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
}

private actor Calls {
    var count = 0
    func hit() { count += 1 }
}

@main struct UnlockHealthProbe {
    static let query = UnblockQuery(Track(source: .qq, playbackID: "fixture-id", name: "fixture",
                                         artistNames: ["fixture"], albumName: "fixture", duration: 200))
    static func audio(_ channel: UnblockChannel) -> UnblockService.Resolved {
        .init(url: URL(string: "https://audio.example/fixture.m4a")!, channel: channel, bitrate: 128, size: 100)
    }

    static func expect(_ condition: Bool, _ message: String) {
        precondition(condition, message)
        print("ok: \(message)")
    }

    static func waitFor(_ condition: @escaping @Sendable () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Fixture did not start")
    }

    @MainActor static func main() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var health = UnlockChannelHealth()
        health.serviceSucceeded(at: now)
        expect(health.audioVerifiedAt == nil, "service reachability never claims audio success")
        health.failed(.recording, message: "no match", at: now)
        expect(health.failureCount == 0 && !health.shouldSkip(at: now), "missing recording never disables a channel")
        health.failed(.connection, message: "timeout", at: now)
        expect(!health.shouldSkip(at: now), "one transient failure still permits playback")
        health.failed(.connection, message: "timeout", at: now)
        expect(health.shouldSkip(at: now.addingTimeInterval(179)), "two failures skip attempts during the cooldown")
        expect(!health.shouldSkip(at: now.addingTimeInterval(180)), "expired negative evidence permits a recovery attempt")
        health.serviceSucceeded(at: now.addingTimeInterval(1))
        expect(health.retryAfter == nil, "a successful service probe recovers a service outage")
        health.failed(.restricted, message: "verification", at: now)
        health.serviceSucceeded(at: now.addingTimeInterval(1))
        expect(health.restriction == "verification" && health.shouldSkip(at: now), "homepage success cannot clear bot verification")
        health.allowManualRetry()
        expect(health.restriction != nil && !health.shouldSkip(at: now), "manual retry permits playback without inventing success")
        health.audioSucceeded(at: now)
        expect(health.restriction == nil && health.audioVerifiedAt == now, "verified audio clears a playback restriction")
        health.failed(.audioConnection, message: "CDN down", at: now)
        health.failed(.audioConnection, message: "CDN down", at: now)
        health.serviceSucceeded(at: now)
        expect(health.shouldSkip(at: now) && health.audioVerifiedAt == nil, "homepage success cannot clear audio transport failures")
        expect(UnlockFailureScope.classify(YouTubeUnlockError.expiredURL) == .recording, "expired signed URLs are track-specific")
        expect(UnlockFailureScope.classify(YouTubeUnlockError.audioHTTP(403)) == .recording, "one denied audio URL cannot disable a whole channel")
        expect(UnlockFailureScope.classify(YouTubeUnlockError.verificationRequired) == .restricted, "verification has a separate channel state")
        expect(UnlockFailureScope.classify(PyncmdError.httpStatus(429)) == .connection, "rate limiting enters cooldown")
        expect(UnlockFailureScope.classify(PyncmdError.streamUnavailable) == .recording, "missing pyncmd stream is not a network outage")

        let suite = "miulu.unlock.fixture.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let calls = Calls()
        let store = UnlockChannelStore(defaults: defaults, probe: { _ in }, resolver: { _, _, _ in
            await calls.hit()
            throw PyncmdError.serviceUnavailable
        })
        expect(store.enabledChannels == [.pyncmd] && store.automaticChecks, "defaults retain pyncmd and keep YouTube opt-in")
        for _ in 0..<2 {
            do { _ = try await store.resolve(query, channel: .pyncmd, bitrate: 320); preconditionFailure() }
            catch PyncmdError.serviceUnavailable { }
        }
        do { _ = try await store.resolve(query, channel: .pyncmd, bitrate: 320); preconditionFailure() }
        catch UnlockChannelError.skipped { }
        expect(await calls.count == 2, "cached outage skips resolver without a playback-time preflight")
        await store.checkNow()
        expect(store.canAttempt(.pyncmd), "manual successful probe re-enables a failed service")
        store.setEnabled(false, for: .pyncmd)
        do { _ = try await store.resolve(query, channel: .pyncmd, bitrate: 320); preconditionFailure() }
        catch UnlockChannelError.skipped { }
        expect(await calls.count == 2, "disabled channel never calls transport")
        store.setEnabled(true, for: .youtube)
        store.setAutomaticChecks(false)
        let restored = UnlockChannelStore(defaults: defaults)
        expect(restored.enabledChannels == [.youtube] && !restored.automaticChecks && restored.health.isEmpty,
               "preferences persist but network verdicts do not survive process restart")

        store.setEnabled(true, for: .pyncmd)
        store.setEnabled(false, for: .youtube)
        let gate = Gate()
        let racing = UnlockChannelStore(defaults: defaults, probe: { _ in
            await gate.wait()
            throw PyncmdError.serviceUnavailable
        }, resolver: { _, channel, _ in audio(channel) })
        let checking = Task { await racing.checkNow() }
        try await waitFor { await gate.entered }
        _ = try await racing.resolve(query, channel: .pyncmd, bitrate: 320)
        racing.recordAudioSuccess(for: .pyncmd, revision: racing.revision(for: .pyncmd))
        await gate.release()
        await checking.value
        expect(racing.health[.pyncmd]?.audioVerifiedAt != nil && racing.health[.pyncmd]?.failureCount == 0,
               "a stale probe cannot overwrite a newer successful playback")

        let resolving = Calls()
        let cancellable = UnlockChannelStore(defaults: defaults, probe: { _ in }, resolver: { _, channel, _ in
            await resolving.hit()
            try await Task.sleep(for: .seconds(20))
            return audio(channel)
        })
        let pending = Task { try await cancellable.resolve(query, channel: .pyncmd, bitrate: 320) }
        try await waitFor { await resolving.count == 1 }
        cancellable.setEnabled(false, for: .pyncmd)
        do { _ = try await pending.value; preconditionFailure() } catch is CancellationError { }
        expect(cancellable.health[.pyncmd] == nil, "disabling cancels active resolution without poisoning health")
        cancellable.setEnabled(true, for: .pyncmd)
        let cancelledByPlayer = Task { try await cancellable.resolve(query, channel: .pyncmd, bitrate: 320) }
        try await waitFor { await resolving.count == 2 }
        cancelledByPlayer.cancel()
        do { _ = try await cancelledByPlayer.value; preconditionFailure() } catch is CancellationError { }
        expect(cancellable.health[.pyncmd] == nil, "skipping a track cancels the underlying resolver without counting failure")

        let oldRevision = racing.revision(for: .pyncmd)
        racing.networkChanged()
        racing.recordAudioSuccess(for: .pyncmd, revision: oldRevision)
        expect(racing.health.isEmpty && racing.canAttempt(.pyncmd), "network changes discard old evidence and reject stale audio callbacks")

        let probes = Calls()
        let scheduled = UnlockChannelStore(defaults: defaults, probe: { _ in await probes.hit() })
        scheduled.setAutomaticChecks(true)
        expect(await probes.count == 0, "inactive app does not run automatic probes")
        scheduled.setRuntimeActive(true)
        try await waitFor { await probes.count == 1 }
        scheduled.setRuntimeActive(false)
        expect(scheduled.checkingChannels.isEmpty, "background suspension cancels automatic probes")
        scheduled.setRuntimeActive(true, refresh: true)
        try await waitFor { await probes.count == 2 }
        scheduled.setAutomaticChecks(false)
        await scheduled.checkNow()
        expect(await probes.count == 3, "foreground entry refreshes once and manual checks work with automatic checks off")
        scheduled.setRuntimeActive(false)

        do {
            _ = try await withUnlockDeadline(seconds: 0.01) {
                try await Task.sleep(for: .seconds(20))
                return 1
            }
            preconditionFailure()
        } catch UnlockChannelError.timedOut { print("ok: deadline cancels outstanding resolution") }
        try await checkExperiments()
        print("Unlock health checks passed; no network or real settings used.")
    }

    @MainActor static func checkExperiments() async throws {
        let suite = "miulu.unlock.experiments.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "unlock.channel.youtube.enabled")
        let experiments = MusicExperimentStore(defaults: defaults)
        let youtubeCalls = Calls()
        let gate = Gate()
        let store = UnlockChannelStore(defaults: defaults, experiments: experiments, probe: { channel in
            if channel == .youtube { await youtubeCalls.hit() }
        }, resolver: { _, channel, _ in
            await gate.wait()
            return audio(channel)
        })
        experiments.onChange = { _ in store.experimentalAvailabilityDidChange() }
        expect(store.availableChannels == [.pyncmd] && !store.canAttempt(.youtube),
               "Labs hides YouTube and overrides legacy channel opt-in")
        await store.checkNow()
        expect(await youtubeCalls.count == 0, "Closed YouTube never runs a service probe")
        do { _ = try await store.resolve(query, channel: .youtube, bitrate: 128); preconditionFailure() }
        catch UnlockChannelError.skipped { }
        expect(await gate.entered == false, "Closed YouTube never enters the resolver")
        experiments.setEnabled(true, for: .youtubeMusic)
        expect(store.availableChannels.contains(.youtube) && store.canAttempt(.youtube), "Labs immediately enables YouTube")
        await store.checkNow()
        expect(await youtubeCalls.count == 1, "Enabled YouTube is included in connection checks")
        let pending = Task { try await store.resolve(query, channel: .youtube, bitrate: 128) }
        try await waitFor { await gate.entered }
        experiments.setEnabled(false, for: .youtubeMusic)
        await gate.release()
        do { _ = try await pending.value; preconditionFailure("Late YouTube result survived Labs disable") }
        catch is CancellationError { }
        expect(store.health[.youtube] == nil && !store.availableChannels.contains(.youtube),
               "Closing Labs cancels pending YouTube resolution and clears channel evidence")
        expect(store.enabledChannels.contains(.pyncmd), "YouTube Labs does not change pyncmd")
    }
}
