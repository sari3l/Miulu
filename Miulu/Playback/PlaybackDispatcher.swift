import Foundation
import Observation

/// Selects one transport at a time and rejects callbacks from superseded loads.
/// AVPlayer item observation/Automix stays in PlayerController during this experiment.
@Observable
@MainActor
final class PlaybackDispatcher {
    let audio = AVPlayerPlaybackEngine()
    private(set) var activeKind: PlaybackEngineKind?
    @ObservationIgnored private let appleMusic: any PlaybackEngine
    @ObservationIgnored private var sessionID = UUID()
    @ObservationIgnored private var playRevision = UUID()
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored var onEvent: ((PlaybackEngineEvent) -> Void)?

    init(appleMusic: (any PlaybackEngine)? = nil) {
        self.appleMusic = appleMusic ?? MusicKitPlaybackEngine()
    }

    private var activeEngine: (any PlaybackEngine)? {
        switch activeKind {
        case .audioURL: audio
        case .appleMusic: appleMusic
        case nil: nil
        }
    }

    var isPrepared: Bool { activeEngine?.isPrepared ?? false }

    /// Existing URL resolution supplies an observed AVPlayerItem itself.
    func activateAudioPlayer() {
        guard activeKind != .audioURL else { return }
        stop()
        activeKind = .audioURL
    }

    func prepare(_ resource: PlaybackResource) async throws {
        stop()
        activeKind = resource.engineKind
        let session = sessionID
        guard let engine = activeEngine else { throw PlaybackEngineError.unsupportedResource }
        engine.onEvent = { [weak self] event in
            guard let self, self.sessionID == session else { return }
            self.onEvent?(event)
        }
        do {
            try await engine.prepare(resource)
            try Task.checkCancellation()
            guard sessionID == session else { throw CancellationError() }
        } catch {
            if sessionID == session { stop() }
            else if activeKind != engine.kind { engine.stop() }
            throw error
        }
    }

    /// MusicKit's asynchronous play may finish after Pause or a source switch.
    func play() {
        guard let engine = activeEngine else { return }
        playTask?.cancel()
        let session = sessionID
        let revision = UUID()
        playRevision = revision
        playTask = Task { [weak self] in
            guard let self, self.sessionID == session, self.playRevision == revision,
                  !Task.isCancelled else { return }
            do {
                try await engine.play()
                if self.sessionID != session {
                    if self.activeKind != engine.kind { engine.stop() }
                } else if self.playRevision == revision, Task.isCancelled {
                    engine.pause()
                }
            } catch {
                guard self.sessionID == session,
                      self.playRevision == revision, !Task.isCancelled else { return }
                self.onEvent?(.failed(error.localizedDescription))
            }
        }
    }

    func pause() {
        playTask?.cancel()
        activeEngine?.pause()
    }

    func stop() {
        sessionID = UUID()
        playTask?.cancel()
        playTask = nil
        // Do not touch MusicKit.shared unless this dispatcher has used it.
        if activeKind == .appleMusic { appleMusic.stop() }
        appleMusic.onEvent = nil
        audio.stop()
        activeKind = nil
    }

    func seek(to time: TimeInterval) {
        guard time.isFinite else { return }
        activeEngine?.seek(to: max(time, 0))
    }
}
