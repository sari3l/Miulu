import Foundation

nonisolated enum PlaybackEngineKind: Equatable, Sendable {
    case audioURL
    case appleMusic
}

nonisolated enum PlaybackResource: Equatable, Sendable {
    case audioURL(URL)
    case appleMusic(songID: String)

    var engineKind: PlaybackEngineKind {
        switch self {
        case .audioURL: .audioURL
        case .appleMusic: .appleMusic
        }
    }
}

nonisolated enum PlaybackEngineEvent: Equatable, Sendable {
    case progress(time: TimeInterval, duration: TimeInterval, isPlaying: Bool)
    case ended
    case pausedExternally
    case failed(String)
}

/// Transport only. Miulu owns the queue, repeat policy, source fallback and history.
@MainActor
protocol PlaybackEngine: AnyObject {
    var kind: PlaybackEngineKind { get }
    var isPrepared: Bool { get }
    var onEvent: ((PlaybackEngineEvent) -> Void)? { get set }
    func prepare(_ resource: PlaybackResource) async throws
    func play() async throws
    func pause()
    func stop()
    func seek(to time: TimeInterval)
}
