import AVFoundation
import Foundation
import SwiftData

@MainActor extension PlaybackIntentProbe {
    static func playbackAuditions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-audition-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("preview.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320_000)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(repeating: 0, count: Int(buffer.frameLength))
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let oldChannels = UnlockChannelStore.shared.enabledChannels
        UnlockChannelStore.shared.enabledChannels = []
        defer { UnlockChannelStore.shared.enabledChannels = oldChannels }
        let gate = QueueGate()
        let catalog = MusicCatalogService(sources: [.qq, .appleMusic]) { request in
            if request.playbackID == "slow-preview" {
                _ = await gate.prepare([IntentFixture.snapshot("slow-preview")])
            }
            if request.playbackID == "failed-preview" { throw MusicServiceError.streamUnavailable }
            return url
        }
        let library = LibraryCollectionStore()
        let native = NativePlaybackFixture()
        let p = PlayerController(catalog: catalog, library: library, playback: PlaybackDispatcher(appleMusic: native))
        p.volume = 0
        defer { p.pause() }
        func track(_ id: String, source: CatalogSource = .qq) -> Track {
            Track(source: source, providerID: id, playbackID: id, name: id, artistNames: ["Audition fixture"], duration: 40)
        }
        let original = track("original")
        let next = track("next")
        let preview = track("preview")
        let secondPreview = track("preview-two")
        p.play(original, in: [original, next], context: context, originTitle: "Preserved queue")
        try await waitUntil("original playing before audition") { p.isPlaybackActive }
        p.seek(7)
        try await waitUntil("original seek settled") { p.currentTime >= 7 }
        p.isShuffled = true
        p.repeatMode = .all
        let item = p.routePlayer.currentItem
        let origin = p.queueOrigin
        let queue = p.queue.map(\.sourceIdentity)
        let history = p.sessionPlaybackHistory.map(\.id)
        p.toggleAudition(preview)
        try await waitUntil("independent audition playing") { p.audition.isPlaying }
        let pausedAt = p.currentTime
        check(!p.isPlaying && p.routePlayer.rate == 0 && p.audition.playerForTesting.rate > 0,
              "audition suspends original audio and advances its separate AVPlayer")
        p.toggleAudition(secondPreview)
        try await waitUntil("replacement audition playing") { p.audition.isPlaying }
        check(p.currentTrack === original && p.routePlayer.currentItem === item && abs(p.currentTime - pausedAt) < 0.15,
              "switching audition preserves the original item and exact pause position")
        p.toggleAudition(secondPreview)
        try await waitUntil("same-row cancellation resumes original") { p.isPlaybackActive }
        check(p.audition.track == nil && p.routePlayer.currentItem === item && p.currentTime >= pausedAt,
              "tapping the auditioning song again resumes the same original item")
        check(p.queue.map(\.sourceIdentity) == queue && p.queueOrigin == origin && p.isShuffled && p.repeatMode == .all
              && p.sessionPlaybackHistory.map(\.id) == history,
              "audition leaves queue, origin, shuffle, repeat and playback history intact")
        await p.waitForPersistenceForTesting()
        check(!library.recordedEvents.contains { $0.snapshot.catalogID.hasPrefix("preview") },
              "audition never writes a normal listening-history event")

        p.pause()
        p.toggleAudition(preview)
        try await waitUntil("audition while original paused") { p.audition.isPlaying }
        p.stopAudition()
        check(!p.isPlaying && p.routePlayer.rate == 0 && p.currentTrack === original,
              "dismissal restores an originally paused song without starting it")
        p.resume()
        try await waitUntil("resume for completion") { p.isPlaybackActive }
        p.toggleAudition(preview)
        try await waitUntil("audition before natural completion") { p.audition.isPlaying }
        await p.audition.playerForTesting.seek(to: CMTime(seconds: 30, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await waitUntil("preview time limit returns to original") { p.audition.track == nil && p.isPlaybackActive }
        check(p.currentTrack === original, "30-second preview completion resumes the original song")

        var failure: String?
        p.toggleAudition(track("failed-preview")) { failure = $0 }
        try await waitUntil("preview failure restores original") { failure != nil && p.isPlaybackActive }
        check(p.audition.track == nil && p.currentTrack === original && p.playbackError == nil,
              "preview resolution failure is reported without damaging main playback")
        p.toggleAudition(track("slow-preview"))
        try await waitUntil("slow preview requested") { await gate.hasEntered("slow-preview") }
        p.stopAudition()
        await gate.release("slow-preview")
        try await waitUntil("main restored after loading cancelled") { p.isPlaybackActive }
        check(p.audition.track == nil && p.audition.playerForTesting.currentItem == nil,
              "late preview resolver cannot restart a dismissed audition")

        p.toggleAudition(preview)
        try await waitUntil("audition before main transport override") { p.audition.isPlaying }
        p.next()
        try await waitUntil("next is an explicit main playback choice") { p.currentTrack === next && p.isPlaybackActive }
        p.stopAudition()
        check(p.audition.track == nil && p.currentTrack === next,
              "a new main playback action cancels audition without restoring the old song")
        p.toggleAudition(preview)
        try await waitUntil("audition before explicit pause") { p.audition.isPlaying }
        p.pause()
        check(p.audition.track == nil && !p.isPlaying && p.routePlayer.rate == 0,
              "explicit pause stops audition and keeps the main queue paused")

        let pendingIntent = p.beginPlaybackIntent()
        p.toggleAudition(preview)
        try await waitUntil("audition while catalog choice is pending") { p.audition.isPlaying }
        p.play(original, in: [original, next], context: context, playbackIntent: pendingIntent)
        try await waitUntil("prepared catalog choice takes over") { p.isPlaybackActive }
        check(p.audition.track == nil && p.currentTrack === original,
              "an accepted asynchronous main playback choice cannot overlap audition audio")

        p.toggleAudition(preview)
        try await waitUntil("audition before end notification") { p.audition.isPlaying }
        let previewItem = p.audition.playerForTesting.currentItem
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: previewItem)
        try await waitUntil("short preview natural end resumes original") { p.audition.track == nil && p.isPlaybackActive }
        check(p.currentTrack === original, "an audio asset shorter than 30 seconds restores playback at its natural end")

        let apple = track("apple-original", source: .appleMusic)
        p.play(apple, context: context)
        try await waitUntil("native original ready") { p.isPlaybackActive }
        p.seek(11)
        let prepares = native.prepareCount
        p.toggleAudition(track("apple-preview", source: .appleMusic))
        try await waitUntil("Apple preview on separate audio player") { p.audition.isPlaying }
        check(!native.isPlaying && native.prepareCount == prepares && native.time == 11,
              "Apple audition uses preview audio without replacing MusicKit's original song")
        p.stopAudition()
        try await waitUntil("native resumes from audition") { native.isPlaying }
        check(native.time == 11 && native.prepareCount == prepares && p.currentTrack === apple,
              "native song resumes at preserved position without rebuilding its queue")
        p.pause()

        let empty = PlayerController(catalog: catalog, library: library)
        empty.volume = 0
        empty.toggleAudition(preview)
        try await waitUntil("audition without previous playback") { empty.audition.isPlaying }
        empty.stopAudition()
        check(empty.currentTrack == nil && empty.queue.isEmpty && !empty.isPlaying && empty.audition.track == nil,
              "closing audition with no original playback returns to silence")
    }
}
