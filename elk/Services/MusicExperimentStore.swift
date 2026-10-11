import Foundation
import Observation

nonisolated enum MusicExperiment: String, Sendable {
    case appleMusic
    case youtubeMusic
}

/// A synchronous snapshot for service registries used outside the UI actor.
nonisolated final class MusicExperimentAccess: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled: Set<MusicExperiment>

    init(enabled: Set<MusicExperiment> = []) { self.enabled = enabled }

    func isEnabled(_ experiment: MusicExperiment) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled.contains(experiment)
    }

    fileprivate func setEnabled(_ value: Bool, for experiment: MusicExperiment) {
        lock.lock()
        defer { lock.unlock() }
        if value { enabled.insert(experiment) } else { enabled.remove(experiment) }
    }
}

@Observable
@MainActor
final class MusicExperimentStore {
    static let shared = MusicExperimentStore()

    private(set) var appleMusicEnabled: Bool
    private(set) var youtubeMusicEnabled: Bool
    nonisolated let access: MusicExperimentAccess
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var onChange: (@MainActor (MusicExperiment) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let appleMusicEnabled = defaults.bool(forKey: Self.key(.appleMusic))
        let youtubeMusicEnabled = defaults.bool(forKey: Self.key(.youtubeMusic))
        self.appleMusicEnabled = appleMusicEnabled
        self.youtubeMusicEnabled = youtubeMusicEnabled
        var enabled = Set<MusicExperiment>()
        if appleMusicEnabled { enabled.insert(.appleMusic) }
        if youtubeMusicEnabled { enabled.insert(.youtubeMusic) }
        access = MusicExperimentAccess(enabled: enabled)
    }

    func setEnabled(_ enabled: Bool, for experiment: MusicExperiment) {
        guard access.isEnabled(experiment) != enabled else { return }
        // Close the service gate before invalidating in-flight work or updating UI.
        access.setEnabled(enabled, for: experiment)
        switch experiment {
        case .appleMusic: appleMusicEnabled = enabled
        case .youtubeMusic: youtubeMusicEnabled = enabled
        }
        defaults.set(enabled, forKey: Self.key(experiment))
        onChange?(experiment)
    }

    private static func key(_ experiment: MusicExperiment) -> String {
        "experiments.\(experiment.rawValue).enabled"
    }
}
