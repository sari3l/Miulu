import AVFoundation
import Foundation
import SwiftData

private actor PlaybackFailureRequests {
    var values: [String] = []
    func append(_ value: String) { values.append(value) }
}

@MainActor extension PlaybackIntentProbe {
    static func terminalPlaybackFailures() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-playback-failure-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("silence.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240_000)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(repeating: 0, count: Int(buffer.frameLength))
        do {
            let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
            try file.write(from: buffer)
        }

        func makeTracks(_ ids: [String], source: CatalogSource = .qq) -> [Track] {
            ids.map { Track(source: source, providerID: $0, playbackID: $0, name: $0,
                            artistNames: ["Fixture"], albumName: "Fixture", duration: 30) }
        }
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false

        for mode in RepeatMode.allCases {
            let requests = PlaybackFailureRequests()
            let player = PlayerController(catalog: MusicCatalogService { request in
                await requests.append(request.playbackID)
                guard request.playbackID == "good" else { throw MusicServiceError.playbackPermissionDenied }
                return audioURL
            }, library: LibraryCollectionStore())
            player.volume = 0
            player.repeatMode = mode
            let tracks = makeTracks(["bad-1", "bad-2", "good"])
            player.play(tracks[0], in: tracks, context: context, originTitle: "failure queue")
            try await waitUntil("skip consecutive unavailable songs in \(mode)") {
                player.currentTrack === tracks[2] && !player.isResolving && player.routePlayer.currentItem?.status == .readyToPlay
            }
            let attempted = await requests.values
            check(attempted == ["bad-1", "bad-2", "good"] && player.isPlaying && player.playbackError == nil,
                  "\(mode): official-only failures skip forward and next playable song clears the old error")
            check(player.queueIndex == 2 && player.queueOrigin?.title == "failure queue" && player.repeatMode == mode,
                  "\(mode): failure advance keeps queue provenance and bypasses repeat without changing its setting")
            player.pause()

            let failedRequests = PlaybackFailureRequests()
            let exhausted = PlayerController(catalog: MusicCatalogService { request in
                await failedRequests.append(request.playbackID)
                throw MusicServiceError.streamUnavailable
            }, library: LibraryCollectionStore())
            exhausted.repeatMode = mode
            let unavailable = makeTracks(["missing-1", "missing-2", "missing-3"])
            exhausted.play(unavailable[0], in: unavailable, context: context)
            try await waitUntil("queue exhausted in \(mode)") {
                exhausted.currentTrack === unavailable[2] && !exhausted.isPlaying && !exhausted.isResolving
            }
            await exhausted.waitForResolutionForTesting()
            let failedAttempts = await failedRequests.values
            check(failedAttempts == unavailable.map(\.playbackID) && exhausted.playbackError != nil,
                  "\(mode): fully unavailable queue attempts every pending song once, then stops with the final error")
        }

        let noSources = PlayerController(catalog: MusicCatalogService(sources: []), library: LibraryCollectionStore())
        let unmapped = makeTracks(["unmapped-1", "unmapped-2"])
        noSources.play(unmapped[0], in: unmapped, context: context)
        try await waitUntil("empty source plan exhausted") { noSources.currentTrack === unmapped[1] && !noSources.isPlaying }
        check(noSources.queueIndex == 1 && noSources.playbackError != nil,
              "No available source mappings still skips to the next pending song and terminates")

        let channelRequests = PlaybackFailureRequests()
        UnlockChannelStore.shared.enabledChannels = [.pyncmd, .youtube]
        UnlockChannelStore.shared.resolver = { query, channel in
            await channelRequests.append("\(channel.rawValue):\(query.playbackID)")
            throw UnblockService.ResolutionError.noMatchingRecording
        }
        let channels = PlayerController(catalog: MusicCatalogService(sources: [.netease]) { request in
            await channelRequests.append("official:\(request.playbackID)")
            guard request.playbackID == "channel-good" else { throw MusicServiceError.streamUnavailable }
            return audioURL
        }, library: LibraryCollectionStore())
        channels.volume = 0
        let channelTracks = makeTracks(["channel-bad", "channel-good"], source: .netease)
        channels.play(channelTracks[0], in: channelTracks, context: context)
        try await waitUntil("all channels exhausted before advancing") {
            channels.currentTrack === channelTracks[1] && !channels.isResolving && channels.routePlayer.currentItem?.status == .readyToPlay
        }
        let channelAttempts = await channelRequests.values
        check(channelAttempts == ["official:channel-bad", "pyncmd:channel-bad", "youtube:channel-bad", "official:channel-good"],
              "Official, pyncmd and YouTube must all fail before advancing to the next recording")
        channels.pause()
        UnlockChannelStore.shared.enabledChannels = []
        UnlockChannelStore.shared.resolver = nil

        let runtimeRequests = PlaybackFailureRequests()
        let runtime = PlayerController(catalog: MusicCatalogService { request in
            await runtimeRequests.append(request.playbackID)
            return audioURL
        }, library: LibraryCollectionStore())
        runtime.volume = 0
        let runtimeTracks = makeTracks(["runtime-a", "runtime-b", "runtime-c"])
        runtime.play(runtimeTracks[0], in: runtimeTracks, context: context)
        try await waitUntil("runtime item attached") { !runtime.isResolving && runtime.routePlayer.currentItem?.status == .readyToPlay }
        let failedItem = runtime.routePlayer.currentItem!
        for _ in 0..<2 {
            NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: failedItem)
        }
        try await waitUntil("runtime failure advances once") {
            runtime.currentTrack === runtimeTracks[1] && !runtime.isResolving && runtime.routePlayer.currentItem?.status == .readyToPlay
        }
        let runtimeAttempts = await runtimeRequests.values
        check(runtimeAttempts == ["runtime-a", "runtime-b"] && runtime.playbackError == nil,
              "AVPlayer runtime failure advances; a duplicate callback from the old item cannot skip the replacement")
        runtime.pause()

        let pauseGate = QueueGate()
        let paused = PlayerController(catalog: MusicCatalogService { _ in
            _ = await pauseGate.prepare([IntentFixture.snapshot("paused-resolution")])
            throw MusicServiceError.streamUnavailable
        }, library: LibraryCollectionStore())
        let pausedTracks = makeTracks(["paused-a", "paused-b"])
        paused.play(pausedTracks[0], in: pausedTracks, context: context)
        try await waitUntil("paused resolution entered") { await pauseGate.hasEntered("paused-resolution") }
        paused.pause()
        await pauseGate.release("paused-resolution")
        await paused.waitForResolutionForTesting()
        check(paused.currentTrack === pausedTracks[0] && !paused.isPlaying && paused.playbackError != nil,
              "A failure arriving after the user pauses does not start the next song")

        let autoplayGate = QueueGate()
        let autoplay = PlayerController(catalog: MusicCatalogService { request in
            if request.playbackID == "autoplay-failed" {
                _ = await autoplayGate.prepare([IntentFixture.snapshot("autoplay-failure-gate")])
                throw MusicServiceError.streamUnavailable
            }
            return audioURL
        }, library: LibraryCollectionStore())
        autoplay.volume = 0
        let seed = makeTracks(["autoplay-failed"])[0]
        autoplay.play(seed, context: context)
        try await waitUntil("autoplay seed resolving") { await autoplayGate.hasEntered("autoplay-failure-gate") }
        let accounts = MusicAccountStore()
        accounts.recommendations = [IntentFixture.snapshot("autoplay-success")]
        autoplay.setAutoplayEnabled(true, context: context, accounts: accounts)
        try await waitUntil("pending autoplay ready") { !autoplay.isLoadingAutoplay && !autoplay.autoplayQueue.isEmpty }
        await autoplayGate.release("autoplay-failure-gate")
        try await waitUntil("failure reaches pending autoplay") {
            autoplay.currentTrack?.providerID == "autoplay-success" && !autoplay.isResolving && autoplay.routePlayer.currentItem?.status == .readyToPlay
        }
        check(autoplay.queueOrigin?.title == "自动连播" && autoplay.playbackError == nil,
              "An exhausted queue continues into already pending autoplay when enabled")
        autoplay.pause()
    }
}
