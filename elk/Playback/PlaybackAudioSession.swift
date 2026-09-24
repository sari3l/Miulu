import Foundation

/// Coalesce overlapping starts without cancelling the system operation when
/// one caller pauses or switches tracks. Each caller checks its own intent.
actor PlaybackAudioSession {
    private let activateSession: @Sendable () async throws -> Void
    private var activation: Task<Void, Error>?

    init(activate: @escaping @Sendable () async throws -> Void) {
        activateSession = activate
    }

    func activate() async throws {
        try Task.checkCancellation()
        if let activation {
            try await activation.value
            try Task.checkCancellation()
            return
        }
        let activateSession = activateSession
        let operation = Task { try await activateSession() }
        activation = operation
        defer { activation = nil }
        try await operation.value
        try Task.checkCancellation()
    }
}

#if os(iOS)
import AVFAudio

nonisolated enum IOSAudioSessionActivation {
    static let shared = PlaybackAudioSession(activate: activate)
    private static let queue = DispatchQueue(label: "app.eonsen.elk.audio-session", qos: .userInitiated)

    static func activate() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                dispatchPrecondition(condition: .notOnQueue(.main))
                let session = AVAudioSession.sharedInstance()
                do {
                    try session.setCategory(.playback, mode: .default)
                    if #available(iOS 27.0, *) {
                        session.activate(options: []) { activated, error in
                            if let error {
                                continuation.resume(throwing: error)
                            } else if activated {
                                continuation.resume()
                            } else {
                                continuation.resume(throwing: ActivationError.notActivated)
                            }
                        }
                    } else {
                        // iOS 26 has no asynchronous activation API. Keep this
                        // blocking call on the dedicated serial queue.
                        try session.setActive(true)
                        continuation.resume()
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private enum ActivationError: LocalizedError {
        case notActivated
        var errorDescription: String? { "系统未能激活音频会话" }
    }
}
#endif
