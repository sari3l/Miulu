import AVFoundation
import Foundation
import Intents
import MediaPlayer
import UIKit

// Isolate the production system bridge from catalog/network and persistence.
@MainActor final class Track {
    let localID = UUID()
    var name: String
    var artistName = "Miulu artist"
    var albumName = "Miulu album"
    var coverURL: String? = "fixture-cover"
    var isFavorite = false
    init(_ name: String) { self.name = name }
}
enum PlaybackEngineKind { case url, appleMusic }
@MainActor final class PlayerController {
    var currentTrack: Track?
    var queue: [Track] = []
    var autoplayQueue: [Track] = []
    var queueIndex = 0
    var activeEngineKind: PlaybackEngineKind? = .url
    var routePlayers = [AVPlayer(), AVPlayer()]
    var routePlayer: AVPlayer { routePlayers[queueIndex % 2] }
    var isPlaying = true
    var isPlaybackActive = true
    var canSeek = true
    var canFavoriteCurrentTrack = true
    var currentTime: Double = 12
    var duration: Double = 180
    var intentID = UUID()
    var resumed = 0
    var requestedItems: [String] = []
    func beginPlaybackIntent() -> UUID { intentID = UUID(); return intentID }
    func isCurrentPlaybackIntent(_ id: UUID) -> Bool { id == intentID }
    func resume() { resumed += 1 }
    func toggle() {}
    func pause() {}
    func next() {}
    func previous() {}
    func toggleCurrentTrackFavorite() {}
    func seek(_ time: Double) {}
    func playWidget(itemID: String, context: Int, playbackIntent: UUID) async throws {
        guard isCurrentPlaybackIntent(playbackIntent) else { throw CancellationError() }
        requestedItems.append(itemID)
    }
}
@MainActor final class CarPlayServices {
    static var shared: CarPlayServices?
    let player: PlayerController
    let context = 0
    var preparation: (() async -> Void)?
    init(_ player: PlayerController) { self.player = player }
    func prepareLocalLibrary() async throws { await preparation?() }
}
enum MusicDisplayText { static func simplified(_ text: String) -> String { text } }
struct ArtworkImageRequest {
    let reference: String
    init?(reference: String, targetSize: Int, displayScale: Int) { self.reference = reference }
}
@MainActor final class ArtworkImagePipeline {
    static let shared = ArtworkImagePipeline()
    let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
        UIColor.systemMint.setFill(); context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
    }.cgImage!
    func cachedImage(for request: ArtworkImageRequest) -> CGImage? { image }
    func image(data: Data, for request: ArtworkImageRequest) async -> CGImage? { image }
}
struct PyncmdArtworkRequest { init?(reference: String) { return nil } }
struct PyncmdArtworkCache {
    static let shared = PyncmdArtworkCache()
    func data(for request: PyncmdArtworkRequest) async throws -> Data { Data() }
}
struct RemoteArtworkCache {
    static let shared = RemoteArtworkCache()
    func data(for url: URL) async throws -> Data { Data() }
}

@main struct SystemMediaChecks {
    @MainActor static func main() async {
        let player = PlayerController()
        let first = Track("First"), second = Track("Second")
        player.currentTrack = first
        player.queue = [first, second]
        let controls = SystemMediaControls(player: player)
        let firstItem = AVPlayerItem(url: URL(fileURLWithPath: "/tmp/miulu-unused.wav"))
        controls.prepare(firstItem, for: first)
        player.routePlayer.replaceCurrentItem(with: firstItem)
        controls.refresh()
        await settle()
        var info = controls.publishedInfoForTesting!
        precondition(info[MPMediaItemPropertyTitle] as? String == "First")
        precondition(info[MPMediaItemPropertyArtist] as? String == first.artistName)
        precondition(info[MPMediaItemPropertyPlaybackDuration] as? Double == 180)
        precondition(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 12)
        precondition(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
        precondition(info[MPMediaItemPropertyArtwork] is MPMediaItemArtwork,
                     "A late cover must reach the session, even with an empty standby player")

        player.isPlaying = false; player.isPlaybackActive = false; player.currentTime = 42
        controls.refresh()
        info = controls.publishedInfoForTesting!
        precondition(info[MPMediaItemPropertyTitle] as? String == "First")
        precondition(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        precondition(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 42)
        precondition(info[MPMediaItemPropertyArtwork] is MPMediaItemArtwork)

        player.currentTrack = second
        controls.refresh()
        precondition(controls.publishedInfoForTesting?[MPMediaItemPropertyTitle] as? String == "First",
                     "An outgoing item cannot be relabelled before the new item is attached")
        let nextItem = AVPlayerItem(url: URL(fileURLWithPath: "/tmp/miulu-next-unused.wav"))
        controls.prepare(nextItem, for: second)
        player.queueIndex = 1
        player.routePlayer.replaceCurrentItem(with: nextItem)
        player.currentTime = 0; player.isPlaying = true; player.isPlaybackActive = true
        controls.refresh()
        precondition(controls.publishedInfoForTesting?[MPMediaItemPropertyTitle] as? String == "Second",
                     "Automix handoff must publish the selected player, not the original player")
        player.currentTime = .nan; player.duration = .infinity
        controls.refresh()
        precondition(controls.publishedInfoForTesting?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 0)
        precondition(controls.publishedInfoForTesting?[MPMediaItemPropertyPlaybackDuration] == nil)
        player.activeEngineKind = .appleMusic
        controls.refresh()
        precondition(controls.publishedInfoForTesting == nil, "MusicKit owns its own session")
        player.activeEngineKind = .url
        player.routePlayer.replaceCurrentItem(with: nil)
        controls.refresh()
        precondition(controls.publishedInfoForTesting == nil, "Stopping must clear the old running timeline")
        player.currentTrack = nil
        controls.refresh()
        precondition(controls.publishedInfoForTesting == nil)

        var donations: [INInteraction] = []
        let suggestions = SystemMediaSuggestions { donations.append($0) }
        suggestions.donate(track: first, artwork: nil)
        suggestions.donate(track: first, artwork: nil)
        await settle()
        precondition(donations.count == 1, "Periodic transport updates must not repeatedly donate")
        let cover = MPMediaItemArtwork(boundsSize: CGSize(width: 24, height: 24)) { _ in
            UIImage(cgImage: ArtworkImagePipeline.shared.image)
        }
        suggestions.donate(track: first, artwork: cover)
        await settle()
        precondition(donations.count == 2, "Add artwork when its load finishes")
        suggestions.donate(track: second, artwork: nil)
        await settle()
        precondition(Set(donations.map(\.identifier)).count == 1, "Replace one continue-playback suggestion")
        let intent = donations.last!.intent as! INPlayMediaIntent
        precondition(intent.mediaItems?.first?.identifier == "track:\(second.localID.uuidString)")
        precondition(intent.resumePlayback == true)

        var attempts = 0
        let failing = SystemMediaSuggestions { _ in attempts += 1; throw CancellationError() }
        let now = Date(timeIntervalSince1970: 1_000)
        failing.donate(track: first, artwork: nil, now: now)
        await settle()
        failing.donate(track: first, artwork: nil, now: now.addingTimeInterval(1))
        await settle()
        precondition(attempts == 1, "Service failures must back off instead of retrying each clock tick")
        failing.donate(track: first, artwork: nil, now: now.addingTimeInterval(61))
        await settle()
        precondition(attempts == 2, "A failed donation must not permanently suppress this track")

        let handler = SystemMediaIntentHandler()
        CarPlayServices.shared = CarPlayServices(player)
        player.currentTrack = second
        let resumed = await response(handler, intent: intent)
        precondition(resumed == .success && player.resumed == 1 && player.requestedItems.isEmpty)
        player.currentTrack = nil
        let cold = await response(handler, intent: intent)
        precondition(cold == .success && player.requestedItems == ["track:\(second.localID.uuidString)"],
                     "Cold suggestions must use Miulu's internal playback route")
        let invalid = INPlayMediaIntent(mediaItems: [INMediaItem(identifier: "qqmusic://play", title: "Other app",
            type: .song, artwork: nil)], mediaContainer: nil, playShuffled: nil, playbackRepeatMode: .unknown,
            resumePlayback: true, playbackQueueLocation: .now, playbackSpeed: nil, mediaSearch: nil)
        let rejected = await response(handler, intent: invalid)
        precondition(rejected == .failure && player.requestedItems.count == 1)
        CarPlayServices.shared?.preparation = { _ = player.beginPlaybackIntent() }
        let superseded = await response(handler, intent: intent)
        precondition(superseded == .failure && player.requestedItems.count == 1,
                     "New user playback must supersede a suggestion waiting on startup")
        print("PASS: Now Playing metadata, artwork, pause, seek clock, standby handoff, provider switch, stop; media donation deduplication, warm/cold resume, foreign IDs and superseded intents")
    }
    @MainActor static func settle() async { for _ in 0..<30 { await Task.yield() } }
    @MainActor static func response(_ handler: SystemMediaIntentHandler, intent: INPlayMediaIntent) async -> INPlayMediaIntentResponseCode {
        await withCheckedContinuation { continuation in
            handler.handle(intent: intent) { continuation.resume(returning: $0.code) }
        }
    }
}
