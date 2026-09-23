import Foundation
import Observation

/// Owns the idle deadline independently of playback's frequent time updates.
@Observable
@MainActor
final class IOSPlaybackChromeState {
    enum Interaction: Hashable {
        case touch, scrubbing, menu, routePicker
    }

    private(set) var isVisible = true
    private var autoHideEnabled = false
    private var interactions: Set<Interaction> = []
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    private let idleDelay: Duration

    init(idleDelay: Duration = .seconds(5)) {
        self.idleDelay = idleDelay
    }

    func setAutoHideEnabled(_ enabled: Bool) {
        guard autoHideEnabled != enabled else { return }
        autoHideEnabled = enabled
        wake()
    }

    func wake() {
        isVisible = true
        scheduleHide()
    }

    func setInteracting(_ interaction: Interaction, active: Bool, revealsControls: Bool = true) {
        let changed: Bool
        if active {
            changed = interactions.insert(interaction).inserted
        } else {
            changed = interactions.remove(interaction) != nil
        }
        if changed {
            if revealsControls || isVisible { wake() }
            else { scheduleHide() }
        }
    }

    func stop() {
        autoHideEnabled = false
        interactions.removeAll()
        wake()
    }

    private func scheduleHide() {
        generation += 1
        hideTask?.cancel()
        hideTask = nil
        guard autoHideEnabled, interactions.isEmpty else { return }
        let request = generation
        let delay = idleDelay
        hideTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
                guard !Task.isCancelled, let self,
                      self.generation == request,
                      self.autoHideEnabled,
                      self.interactions.isEmpty else { return }
                self.isVisible = false
            } catch is CancellationError {
                // A new interaction or a closed player invalidates the deadline.
            } catch {}
        }
    }
}
