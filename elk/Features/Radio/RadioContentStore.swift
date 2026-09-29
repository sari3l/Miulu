import Foundation
import Observation

enum RadioLoadPhase: Equatable {
    case idle, loading, loaded, empty
    case failed(String)
}

struct RadioSourceState {
    var phase: RadioLoadPhase = .idle
    var sections: [MusicRadioSectionSnapshot] = []
    let contextID: String
    var loadedAt: Date?
}

/// Owned by the navigation shell so tab switches preserve both content and work
/// in flight. Account/session identity keeps personalized stations isolated.
@Observable @MainActor
final class RadioContentStore {
    private var states: [CatalogSource: RadioSourceState] = [:]
    @ObservationIgnored private var loads: [CatalogSource: (id: UUID, context: String, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private let lifetime: TimeInterval

    init(lifetime: TimeInterval = 15 * 60) { self.lifetime = lifetime }

    func state(for source: CatalogSource, contextID: String) -> RadioSourceState {
        guard let state = states[source], state.contextID == contextID else {
            return RadioSourceState(contextID: contextID)
        }
        return state
    }

    func load(
        source: CatalogSource, contextID: String, forceRefresh: Bool = false,
        fetch: @escaping @MainActor () async throws -> [MusicRadioSectionSnapshot]
    ) async {
        if let load = loads[source], load.context == contextID {
            await load.task.value
            return
        }
        let previous = state(for: source, contextID: contextID)
        if !forceRefresh, let loadedAt = previous.loadedAt,
           Date.now.timeIntervalSince(loadedAt) < lifetime { return }

        loads[source]?.task.cancel()
        let id = UUID()
        var loading = previous
        loading.phase = .loading
        states[source] = loading
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if loads[source]?.id == id { loads[source] = nil } }
            do {
                let sections = try await fetch()
                try Task.checkCancellation()
                guard loads[source]?.id == id else { return }
                guard sections.allSatisfy({ $0.source == source && $0.radios.allSatisfy { $0.source == source } }) else {
                    throw MusicServiceError.invalidResponse
                }
                states[source] = RadioSourceState(
                    phase: sections.isEmpty ? .empty : .loaded,
                    sections: sections, contextID: contextID, loadedAt: .now
                )
            } catch is CancellationError {
                guard loads[source]?.id == id else { return }
                states[source] = previous
            } catch {
                guard loads[source]?.id == id else { return }
                var failed = previous
                failed.phase = .failed(error.localizedDescription)
                states[source] = failed
            }
        }
        loads[source] = (id, contextID, task)
        await task.value
    }
}
