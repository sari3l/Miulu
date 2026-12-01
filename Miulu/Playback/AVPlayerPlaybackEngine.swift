import AVFoundation
import Foundation
import Observation

/// The spare player remains available for the existing URL-only Automix path.
@Observable
@MainActor
final class AVPlayerPlaybackEngine: PlaybackEngine {
    let kind = PlaybackEngineKind.audioURL
    private(set) var player = AVPlayer()
    private(set) var standbyPlayer = AVPlayer()
    @ObservationIgnored var onEvent: ((PlaybackEngineEvent) -> Void)?

    var isPrepared: Bool { player.currentItem?.status == .readyToPlay }

    func prepare(_ resource: PlaybackResource) async throws {
        guard case .audioURL(let url) = resource else { throw PlaybackEngineError.unsupportedResource }
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isPlayable) else { throw PlaybackEngineError.unplayable }
        try Task.checkCancellation()
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
    }

    func play() async throws { player.play() }
    func pause() { player.pause(); standbyPlayer.pause() }

    func stop() {
        for engine in [player, standbyPlayer] {
            engine.cancelPendingPrerolls()
            engine.pause()
            engine.replaceCurrentItem(with: nil)
        }
    }

    func seek(to time: TimeInterval) {
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func swapForAutomix() {
        let outgoing = player
        player = standbyPlayer
        standbyPlayer = outgoing
    }
}

nonisolated enum PlaybackEngineError: LocalizedError {
    case unsupportedResource
    case unplayable

    var errorDescription: String? {
        switch self {
        case .unsupportedResource: "播放器不支持该音乐来源"
        case .unplayable: "该歌曲暂时无法播放"
        }
    }
}
