import Foundation
import Network
import Observation

@Observable
@MainActor
final class UnlockChannelStore {
    static let shared = UnlockChannelStore(experiments: .shared)
    static let checkInterval: TimeInterval = 180

    private var configuredChannels: Set<UnblockChannel>
    var enabledChannels: Set<UnblockChannel> {
        guard let experiments else { return configuredChannels }
        var enabled = configuredChannels
        enabled.remove(.youtube)
        if experiments.youtubeMusicEnabled { enabled.insert(.youtube) }
        return enabled
    }
    var availableChannels: [UnblockChannel] {
        UnblockChannel.allCases.filter { $0 != .youtube || experiments?.youtubeMusicEnabled != false }
    }
    private(set) var automaticChecks: Bool
    private(set) var health: [UnblockChannel: UnlockChannelHealth] = [:]
    private(set) var checkingChannels: Set<UnblockChannel> = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let experiments: MusicExperimentStore?
    @ObservationIgnored private let probe: @Sendable (UnblockChannel) async throws -> Void
    @ObservationIgnored private let resolver: @Sendable (UnblockQuery, UnblockChannel, Int) async throws -> UnblockService.Resolved
    @ObservationIgnored private var checks: [UnblockChannel: Task<Void, Never>] = [:]
    @ObservationIgnored private var requests: [UUID: (UnblockChannel, Task<UnblockService.Resolved, Error>)] = [:]
    @ObservationIgnored private var recoveryRequests: Set<UnblockChannel> = []
    @ObservationIgnored private var revisions: [UnblockChannel: UInt64] = [:]
    @ObservationIgnored private var evidenceRevisions: [UnblockChannel: UInt64] = [:]
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var monitorID = UUID()
    @ObservationIgnored private var networkSignature: String?
    @ObservationIgnored private var runtimeActive = false

    init(
        defaults: UserDefaults = .standard,
        experiments: MusicExperimentStore? = nil,
        probe: @escaping @Sendable (UnblockChannel) async throws -> Void = { channel in
            switch channel {
            case .pyncmd: try await PyncmdClient.shared.checkService()
            case .youtube: try await YouTubeUnlockProvider.shared.checkService()
            }
        },
        resolver: @escaping @Sendable (UnblockQuery, UnblockChannel, Int) async throws -> UnblockService.Resolved = { query, channel, bitrate in
            try await UnblockService.resolve(query, bitrate: bitrate, channel: channel)
        }
    ) {
        self.defaults = defaults
        self.experiments = experiments
        self.probe = probe
        self.resolver = resolver
        configuredChannels = Set(UnblockChannel.allCases.filter {
            defaults.object(forKey: Self.key(for: $0)) as? Bool ?? ($0 == .pyncmd)
        })
        automaticChecks = defaults.object(forKey: "unlock.automaticChecks") as? Bool ?? true
    }

    private static func key(for channel: UnblockChannel) -> String { "unlock.channel.\(channel.rawValue).enabled" }

    func setEnabled(_ enabled: Bool, for channel: UnblockChannel) {
        if channel == .youtube, let experiments {
            experiments.setEnabled(enabled, for: .youtubeMusic)
            return
        }
        guard enabledChannels.contains(channel) != enabled else { return }
        defaults.set(enabled, forKey: Self.key(for: channel))
        if enabled { configuredChannels.insert(channel) } else { configuredChannels.remove(channel) }
        reset(channel)
        if enabled, automaticChecks, runtimeActive { startCheck(channel, force: true) }
    }

    func experimentalAvailabilityDidChange() {
        reset(.youtube)
        if enabledChannels.contains(.youtube), automaticChecks, runtimeActive { startCheck(.youtube, force: true) }
    }

    func setAutomaticChecks(_ enabled: Bool) {
        automaticChecks = enabled
        defaults.set(enabled, forKey: "unlock.automaticChecks")
        updateScheduling()
    }

    /// iOS can run only while active or granted execution time for playback.
    /// The system may suspend the process; this is not a background wake promise.
    func setRuntimeActive(_ active: Bool, refresh: Bool = false) {
        runtimeActive = active
        updateScheduling()
        if active, automaticChecks, refresh {
            for channel in enabledChannels { startCheck(channel, force: true) }
        }
    }

    func revision(for channel: UnblockChannel) -> UInt64 { revisions[channel, default: 0] }

    func canAttempt(_ channel: UnblockChannel, at now: Date = Date()) -> Bool {
        enabledChannels.contains(channel)
            && !(health[channel]?.shouldSkip(at: now) ?? false)
            && !recoveryRequests.contains(channel)
    }

    func checkNow() async {
        for channel in enabledChannels {
            health[channel, default: UnlockChannelHealth()].allowManualRetry()
            startCheck(channel, force: true)
        }
        let pending = Array(checks.values)
        for task in pending { await task.value }
    }

    func resolve(_ query: UnblockQuery, channel: UnblockChannel, bitrate: Int) async throws -> UnblockService.Resolved {
        try Task.checkCancellation()
        guard canAttempt(channel) else { throw UnlockChannelError.skipped(channel.displayName) }
        let revision = revision(for: channel)
        let isRecovery = health[channel]?.retryAfter != nil
        if isRecovery { recoveryRequests.insert(channel) }
        let id = UUID()
        let resolver = resolver
        let task = Task {
            try await withUnlockDeadline(seconds: channel == .youtube ? 12 : 10) {
                try await resolver(query, channel, bitrate)
            }
        }
        requests[id] = (channel, task)
        defer {
            requests[id] = nil
            if revision == self.revision(for: channel), isRecovery { recoveryRequests.remove(channel) }
        }
        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            try Task.checkCancellation()
            guard revision == self.revision(for: channel), enabledChannels.contains(channel) else { throw CancellationError() }
            evidenceRevisions[channel, default: 0] &+= 1
            health[channel, default: UnlockChannelHealth()].serviceSucceeded(at: Date())
            return result
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            guard revision == self.revision(for: channel), enabledChannels.contains(channel) else { throw CancellationError() }
            let scope = UnlockFailureScope.classify(error)
            // Even a track-specific result supersedes a probe started earlier.
            evidenceRevisions[channel, default: 0] &+= 1
            health[channel, default: UnlockChannelHealth()].failed(scope, message: error.localizedDescription, at: Date())
            throw error
        }
    }

    func recordAudioSuccess(for channel: UnblockChannel, revision: UInt64) {
        guard enabledChannels.contains(channel), revision == self.revision(for: channel) else { return }
        evidenceRevisions[channel, default: 0] &+= 1
        health[channel, default: UnlockChannelHealth()].audioSucceeded(at: Date())
    }

    func networkChanged() {
        for channel in UnblockChannel.allCases { reset(channel) }
        if runtimeActive, automaticChecks {
            for channel in enabledChannels { startCheck(channel, force: true) }
        }
    }

    private func reset(_ channel: UnblockChannel) {
        revisions[channel, default: 0] &+= 1
        checks.removeValue(forKey: channel)?.cancel()
        checkingChannels.remove(channel)
        for (_, request) in requests where request.0 == channel { request.1.cancel() }
        recoveryRequests.remove(channel)
        health[channel] = nil
    }

    private func updateScheduling() {
        guard runtimeActive, automaticChecks else {
            timer?.cancel()
            timer = nil
            monitor?.cancel()
            monitor = nil
            monitorID = UUID()
            networkSignature = nil
            // Cancel automatic probes when the app cannot execute or checking is disabled.
            for channel in Array(checks.keys) {
                checks.removeValue(forKey: channel)?.cancel()
                checkingChannels.remove(channel)
            }
            return
        }
        guard timer == nil else { return }
        startNetworkMonitor()
        timer = Task { [weak self] in
            var firstCheck = true
            while !Task.isCancelled {
                guard let self else { return }
                for channel in self.enabledChannels { self.startCheck(channel, force: firstCheck) }
                firstCheck = false
                do { try await Task.sleep(for: .seconds(Self.checkInterval)) }
                catch { return }
            }
        }
    }

    private func startCheck(_ channel: UnblockChannel, force: Bool) {
        guard enabledChannels.contains(channel), checks[channel] == nil else { return }
        if !force, let checkedAt = health[channel]?.checkedAt,
           Date().timeIntervalSince(checkedAt) < Self.checkInterval { return }
        let revision = revision(for: channel)
        let evidence = evidenceRevisions[channel, default: 0]
        let probe = probe
        checkingChannels.insert(channel)
        checks[channel] = Task { [weak self] in
            let result: Result<Void, Error>
            do {
                try await withUnlockDeadline(seconds: 4) { try await probe(channel) }
                result = .success(())
            } catch { result = .failure(error) }
            guard !Task.isCancelled, let self, revision == self.revision(for: channel) else { return }
            self.checks[channel] = nil
            self.checkingChannels.remove(channel)
            guard evidence == self.evidenceRevisions[channel, default: 0] else { return }
            switch result {
            case .success:
                self.health[channel, default: UnlockChannelHealth()].serviceSucceeded(at: Date())
            case .failure(let error):
                if error is CancellationError { return }
                let scope = UnlockFailureScope.classify(error)
                // An invalid health response is a service failure, never a missing song.
                self.health[channel, default: UnlockChannelHealth()].failed(
                    scope == .recording ? .connection : scope, message: error.localizedDescription, at: Date()
                )
            }
        }
    }

    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        let id = UUID()
        monitorID = id
        monitor.pathUpdateHandler = { [weak self] path in
            let signature = "\(path.status)|\(path.isExpensive)|\(path.isConstrained)|"
                + path.availableInterfaces.map { "\($0.type):\($0.name)" }.sorted().joined(separator: ",")
            Task { @MainActor [weak self] in
                guard let self, self.monitorID == id, self.runtimeActive, self.automaticChecks else { return }
                let previous = self.networkSignature
                self.networkSignature = signature
                if let previous, previous != signature { self.networkChanged() }
            }
        }
        self.monitor = monitor
        monitor.start(queue: DispatchQueue(label: "app.eonsen.elk.unlock-network"))
    }
}
