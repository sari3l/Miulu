#if os(iOS)
import Intents
import MediaPlayer
import OSLog
import UIKit

/// One resumable Miulu suggestion, backed by the same local snapshot as widgets.
/// Provider IDs and provider app URLs never become system playback destinations.
@MainActor
final class SystemMediaSuggestions {
    private var donatedTrackID: UUID?
    private var donatedArtwork = false
    private let donateInteraction: (INInteraction) async throws -> Void
    private var donationTask: Task<Void, Never>?
    private var donationRevision = UUID()
    private var retryAfter = Date.distantPast

    init(donateInteraction: @escaping (INInteraction) async throws -> Void = { interaction in
        try await interaction.donate()
    }) {
        self.donateInteraction = donateInteraction
    }

    func donate(track: Track, artwork: MPMediaItemArtwork?, now: Date = .now) {
        guard now >= retryAfter else { return }
        let hasArtwork = artwork != nil
        guard donatedTrackID != track.localID || (hasArtwork && !donatedArtwork) else { return }
        donatedTrackID = track.localID
        donatedArtwork = hasArtwork
        let data = artwork?.image(at: CGSize(width: 300, height: 300))?.jpegData(compressionQuality: 0.8)
        let item = INMediaItem(identifier: "track:\(track.localID.uuidString)",
            title: MusicDisplayText.simplified(track.name), type: .song,
            artwork: data.map { INImage(imageData: $0) },
            artist: MusicDisplayText.simplified(track.artistName))
        let intent = INPlayMediaIntent(mediaItems: [item], mediaContainer: nil,
            playShuffled: nil, playbackRepeatMode: .unknown, resumePlayback: true,
            playbackQueueLocation: .now, playbackSpeed: nil, mediaSearch: nil)
        intent.suggestedInvocationPhrase = "在 Miulu 继续播放"
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.identifier = "miulu.continue-playback"
        let previous = donationTask
        let revision = UUID()
        donationRevision = revision
        // Finish an in-flight system write before replacing our one suggestion.
        // Skip intermediate requests superseded while that write was pending.
        donationTask = Task { [weak self] in
            await previous?.value
            guard let self, self.donationRevision == revision else { return }
            do {
                try await self.donateInteraction(interaction)
            } catch {
                guard self.donationRevision == revision else { return }
                self.donatedTrackID = nil
                self.donatedArtwork = false
                self.retryAfter = now.addingTimeInterval(60)
                Logger(subsystem: "app.eonsen.elk", category: "MediaSuggestions")
                    .debug("Media donation failed: \(error.localizedDescription, privacy: .public)")
            }
            if self.donationRevision == revision { self.donationTask = nil }
        }
    }
}

@MainActor
final class SystemMediaIntentHandler: NSObject, INPlayMediaIntentHandling {
    func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
        Task { @MainActor in
            guard let services = CarPlayServices.shared,
                  let itemID = intent.mediaItems?.first?.identifier,
                  itemID.hasPrefix("track:"),
                  UUID(uuidString: String(itemID.dropFirst(6))) != nil else {
                completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                return
            }
            let player = services.player
            let playbackIntent = player.beginPlaybackIntent()
            do {
                try await services.prepareLocalLibrary()
                guard player.isCurrentPlaybackIntent(playbackIntent) else { throw CancellationError() }
                if let track = player.currentTrack, itemID == "track:\(track.localID.uuidString)" {
                    player.resume()
                } else {
                    try await player.playWidget(itemID: itemID, context: services.context,
                                                playbackIntent: playbackIntent)
                }
                completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
            } catch {
                completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
            }
        }
    }
}
#endif
