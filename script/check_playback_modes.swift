import AVFoundation
import Foundation
import SwiftData

@MainActor extension PlaybackIntentProbe {
    static func playbackModesAndTransitions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-playback-modes-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("silence.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240_000)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(repeating: 0, count: Int(buffer.frameLength))
        try AVAudioFile(forWriting: audioURL, settings: format.settings).write(from: buffer)
        let shortAudioURL = directory.appendingPathComponent("short-silence.wav")
        buffer.frameLength = 16_000
        try AVAudioFile(forWriting: shortAudioURL, settings: format.settings).write(from: buffer)
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        func tracks(_ ids: [String]) -> [Track] {
            ids.map { Track(source: .qq, providerID: $0, playbackID: $0, name: $0,
                            artistNames: ["Mode fixture"], duration: 30) }
        }
        func player(_ ids: [String]) -> PlayerController {
            let result = PlayerController(catalog: MusicCatalogService { _ in audioURL },
                                          library: LibraryCollectionStore(), randomQueueOffset: { $0 - 1 })
            result.volume = 0
            let queue = tracks(ids)
            result.play(queue[0], in: queue, context: context)
            return result
        }
        func ready(_ player: PlayerController) async throws {
            try await waitUntil("player ready: \(player.currentTrack?.providerID ?? "nil")") {
                !player.isResolving && player.routePlayer.currentItem?.status == .readyToPlay
            }
        }
        func ended(_ player: PlayerController) {
            NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime,
                                            object: player.routePlayer.currentItem!)
        }

        let empty = PlayerController(catalog: MusicCatalogService { _ in audioURL },
                                     library: LibraryCollectionStore())
        check(!empty.canPlayPreviousTrack && !empty.canPlayNextTrack,
              "An empty player has no previous or next navigation")

        for mode in RepeatMode.allCases {
            let p = player(["manual-A", "manual-B", "manual-C"])
            p.repeatMode = mode
            try await ready(p)
            check(!p.canPlayPreviousTrack && p.canPlayNextTrack,
                  "\(mode): first song has pending music but no playback history")
            let oldItem = p.routePlayer.currentItem!
            p.next()
            check(p.currentTrack?.providerID == "manual-B", "\(mode): manual next always leaves the current song")
            try await ready(p)
            p.seek(8)
            check(p.canPlayPreviousTrack && p.canPlayNextTrack,
                  "\(mode): middle song exposes history and pending music")
            p.previous()
            check(p.currentTrack?.providerID == "manual-A", "\(mode): previous returns actual history even after three seconds")
            try await ready(p)
            check(!p.canPlayPreviousTrack && p.canPlayNextTrack,
                  "\(mode): going back to the first song exhausts history and restores pending music")
            p.next()
            try await ready(p)
            NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: oldItem)
            check(p.currentTrack?.providerID == "manual-B", "\(mode): stale end callback cannot override a transport command")
            p.pause()
        }

        let single = player(["single-A", "single-B"])
        single.repeatMode = .one
        try await ready(single)
        let repeatingItem = single.routePlayer.currentItem
        single.seek(8)
        ended(single)
        check(single.currentTrack?.providerID == "single-A" && single.routePlayer.currentItem === repeatingItem
              && single.upcoming.count == 1, "Natural repeat-one reuses the same song without consuming pending music")
        single.next()
        try await ready(single)
        check(single.canPlayPreviousTrack && !single.canPlayNextTrack,
              "Repeat-one at queue end has history but no manual next destination")
        single.next()
        check(!single.isPlaying && single.currentTrack?.providerID == "single-B",
              "Manual next at queue end does not restart repeat-one")

        let shuffled = player(["shuffle-A", "shuffle-B", "shuffle-C", "shuffle-D"])
        shuffled.isShuffled = true
        check(shuffled.canPlayNextTrack, "Shuffle keeps pending songs available for manual next")
        shuffled.next()
        check(shuffled.currentTrack?.providerID == "shuffle-D" && shuffled.upcoming.map(\.providerID) == ["shuffle-B", "shuffle-C"],
              "Shuffle draws only from pending entries and removes the chosen entry")
        shuffled.next()
        check(shuffled.currentTrack?.providerID == "shuffle-C", "Shuffle never redraws already consumed history")
        shuffled.previous()
        check(shuffled.currentTrack?.providerID == "shuffle-D", "Shuffle previous follows actual playback order")
        shuffled.next()
        check(shuffled.currentTrack?.providerID == "shuffle-C", "Next after previous returns to the interrupted occurrence")
        let inserted = tracks(["priority"])[0]
        shuffled.playNext(inserted, context: context)
        shuffled.next()
        check(shuffled.currentTrack === inserted, "Explicit Play Next takes precedence over random selection")
        shuffled.pause()

        let loop = player(["loop-A", "loop-B", "loop-C"])
        loop.repeatMode = .all
        let oneSongLoop = player(["loop-only"])
        oneSongLoop.repeatMode = .all
        check(oneSongLoop.canPlayNextTrack, "Repeat-all keeps the existing single-song cycle available")
        oneSongLoop.repeatMode = .off
        check(!oneSongLoop.canPlayNextTrack, "Disabling repeat-all removes the exhausted queue's next destination")
        oneSongLoop.pause()
        loop.next(); loop.next(); loop.next()
        check(loop.currentTrack?.providerID == "loop-A" && loop.upcoming.map(\.providerID) == ["loop-B", "loop-C"],
              "Repeat-all rebuilds the exhausted queue from the completed cycle in playback order")
        loop.isShuffled = true
        loop.next(); loop.next(); loop.next()
        check(loop.currentTrack?.providerID == "loop-B" && loop.upcoming.count == 2,
              "A rebuilt repeat-all cycle applies shuffle afresh")
        loop.pause()

        let auto = player(["auto-seed", "auto-explicit"])
        let accounts = MusicAccountStore()
        accounts.recommendations = (0..<6).map { IntentFixture.snapshot("auto-\($0)") }
        auto.repeatMode = .all
        auto.setAutoplayEnabled(true, context: context, accounts: accounts)
        try await waitUntil("initial autoplay batch") { !auto.isLoadingAutoplay && auto.autoplayQueue.count == 6 }
        auto.next()
        check(auto.currentTrack?.providerID == "auto-explicit", "Explicit pending songs precede autoplay")
        auto.next()
        check(auto.currentTrack?.providerID == "auto-0" && auto.upcoming.count == 5,
              "Autoplay appends an entire batch before repeat-all can recycle history")
        accounts.recommendations = (6..<12).map { IntentFixture.snapshot("auto-\($0)") }
        auto.next()
        try await waitUntil("autoplay low-water refill") { !auto.isLoadingAutoplay && auto.autoplayQueue.count == 6 }
        check(auto.upcoming.count == 4 && auto.autoplayQueue.first?.providerID == "auto-6",
              "Autoplay replenishes a low queue without dropping existing pending music")
        auto.setAutoplayEnabled(false, context: context, accounts: accounts)
        check(auto.autoplayQueue.isEmpty && auto.upcoming.count == 4, "Disabling autoplay cancels future additions and preserves the committed queue")
        auto.pause()

        for action in ["continue", "pause", "previous"] {
            let waiting = player(["waiting-\(action)"])
            let gate = QueueGate()
            let delayed = MusicAccountStore()
            let id = "delayed-\(action)"
            delayed.recommendations = [IntentFixture.snapshot(id)]
            delayed.recommendationGate = gate
            waiting.setAutoplayEnabled(true, context: context, accounts: delayed)
            try await waitUntil("recommendations suspended") { await gate.hasEntered(id) }
            check(!waiting.canPlayNextTrack,
                  "An in-flight autoplay request without queued music has no next destination yet")
            try await ready(waiting)
            ended(waiting)
            if action == "pause" { waiting.pause() }
            if action == "previous" {
                waiting.previous()
                try await ready(waiting)
                try await waitUntil("previous restarts audio while recommendations wait") {
                    waiting.routePlayer.timeControlStatus == .playing
                }
            }
            delayed.recommendationGate = nil
            await gate.release(id)
            try await waitUntil("recommendations complete") { !waiting.isLoadingAutoplay }
            switch action {
            case "pause": check(!waiting.isPlaying, "Pause cancels waiting autoplay; late results cannot resume audio")
            case "previous": check(waiting.isPlaying && waiting.currentTrack?.providerID == "waiting-previous",
                                   "Previous at the first song cancels waiting autoplay and restarts the current song")
            default: check(waiting.currentTrack?.providerID == id,
                           "Natural queue exhaustion waits for in-flight autoplay and continues on arrival")
            }
            waiting.pause()
        }

        let mix = player(["mix-A", "mix-B", "mix-C"])
        mix.volume = 0.8 // The fixture contains only zero samples; inspect real engine gains.
        mix.isAutomixEnabled = true
        try await ready(mix)
        mix.seek(12)
        try await waitUntil("next player preroll") { mix.isAutomixPreparedForTesting }
        let outgoing = mix.routePlayer
        check(mix.currentTrack?.providerID == "mix-A" && mix.upcoming.count == 2
              && mix.routePlayers.first(where: { $0 !== outgoing })?.rate == 0,
              "Automix preloads silently without consuming the queue")
        // Seek directly on the engine to accelerate real playback without
        // invoking the user seek command (which intentionally cancels preload).
        await outgoing.seek(to: CMTime(seconds: 25.1, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await waitUntil("two players overlap") {
            mix.isMixingForTesting && mix.routePlayer !== outgoing && mix.routePlayer.currentTime().seconds > 0.3
        }
        let incoming = mix.routePlayer
        check(outgoing.rate > 0 && incoming.rate > 0 && outgoing.volume > incoming.volume && incoming.volume > 0,
              "Automix starts the next real AVPlayer before the outgoing song ends and fades it in")
        try await waitUntil("fade midpoint") { incoming.currentTime().seconds > 2.6 }
        check(incoming.volume > outgoing.volume && outgoing.volume > 0 && incoming.volume < Float(mix.volume),
              "Both tracks overlap; outgoing gain decreases while incoming gain increases")
        try await waitUntil("fade completes") { !mix.isMixingForTesting }
        check(outgoing.currentItem == nil && outgoing.rate == 0 && abs(incoming.volume - 0.8) < 0.001,
              "Completed fade releases the outgoing player and restores the configured volume")

        mix.seek(12)
        try await waitUntil("second preroll") { mix.isAutomixPreparedForTesting }
        await incoming.seek(to: CMTime(seconds: 25.1, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await waitUntil("second overlap") { mix.isMixingForTesting }
        mix.previous()
        try await ready(mix)
        check(mix.currentTrack?.providerID == "mix-B" && !mix.isMixingForTesting
              && mix.routePlayers.filter { $0.currentItem != nil }.count == 1,
              "Manual previous cancels an active mix immediately and restores actual history")
        mix.pause()
        check(mix.routePlayers.allSatisfy { $0.rate == 0 }, "Pause stops every engine after a transition")

        for action in ["next", "pause", "seek", "disable", "failure"] {
            let interrupted = player(["interrupt-A", "interrupt-B", "interrupt-C"])
            interrupted.isAutomixEnabled = true
            try await ready(interrupted)
            interrupted.seek(12)
            try await waitUntil("interrupt preroll \(action)") { interrupted.isAutomixPreparedForTesting }
            await interrupted.routePlayer.seek(to: CMTime(seconds: 25.1, preferredTimescale: 600),
                                               toleranceBefore: .zero, toleranceAfter: .zero)
            try await waitUntil("interrupt overlap \(action)") { interrupted.isMixingForTesting }
            switch action {
            case "next": interrupted.next(); try await ready(interrupted)
            case "pause": interrupted.pause()
            case "seek": interrupted.seek(10)
            case "disable": interrupted.toggleAutomix()
            default:
                NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime,
                                                object: interrupted.routePlayer.currentItem!)
                try await ready(interrupted)
            }
            check(!interrupted.isMixingForTesting && interrupted.routePlayers.filter { $0.currentItem != nil }.count == 1,
                  "\(action): interrupts an active overlap and releases the outgoing audio")
            check(interrupted.currentTrack?.providerID == (["next", "failure"].contains(action) ? "interrupt-C" : "interrupt-B"),
                  "\(action): retains the correct selected occurrence after interrupting a mix")
            if action == "pause" {
                check(interrupted.routePlayers.allSatisfy { $0.rate == 0 }, "Pause during overlap immediately stops both tracks")
            }
            interrupted.pause()
        }

        let repeatMix = player(["repeat-mix-A", "repeat-mix-B"])
        repeatMix.isAutomixEnabled = true
        repeatMix.repeatMode = .one
        try await ready(repeatMix)
        repeatMix.seek(26)
        try await waitUntil("repeat-one playing near end") { repeatMix.routePlayer.currentTime().seconds > 26.1 }
        check(!repeatMix.isAutomixPreparedForTesting && !repeatMix.isMixingForTesting
              && repeatMix.currentTrack?.providerID == "repeat-mix-A", "Automix cannot consume a pending song during natural repeat-one")
        repeatMix.pause()

        for useAutoplay in [false, true] {
            let boundary = player(useAutoplay ? ["boundary-seed"] : ["boundary-A", "boundary-B"])
            boundary.repeatMode = .all
            let boundaryAccounts = MusicAccountStore()
            if useAutoplay {
                boundaryAccounts.recommendations = [IntentFixture.snapshot("boundary-auto")]
                boundary.setAutoplayEnabled(true, context: context, accounts: boundaryAccounts)
                try await waitUntil("boundary recommendations") { !boundary.isLoadingAutoplay }
            } else { boundary.next() }
            boundary.isAutomixEnabled = true
            try await ready(boundary)
            boundary.seek(12)
            try await waitUntil("boundary preroll") { boundary.isAutomixPreparedForTesting }
            await boundary.routePlayer.seek(to: CMTime(seconds: 25.1, preferredTimescale: 600),
                                            toleranceBefore: .zero, toleranceAfter: .zero)
            try await waitUntil("boundary overlap") { boundary.isMixingForTesting }
            check(boundary.currentTrack?.providerID == (useAutoplay ? "boundary-auto" : "boundary-A")
                  && (useAutoplay || boundary.upcoming.map(\.providerID) == ["boundary-B"]),
                  useAutoplay ? "Automix joins autoplay before repeat-all at a queue boundary"
                              : "Automix rebuilds and enters the next repeat-all cycle without losing pending tracks")
            boundary.pause()
            boundary.setAutoplayEnabled(false, context: context, accounts: boundaryAccounts)
        }

        let short = PlayerController(catalog: MusicCatalogService { request in
            request.playbackID == "short-B" ? shortAudioURL : audioURL
        }, library: LibraryCollectionStore())
        short.volume = 0
        let shortTracks = tracks(["short-A", "short-B", "short-C"])
        short.play(shortTracks[0], in: shortTracks, context: context)
        short.isAutomixEnabled = true
        try await ready(short)
        short.seek(12)
        try await waitUntil("short incoming preroll") { short.isAutomixPreparedForTesting }
        await short.routePlayer.seek(to: CMTime(seconds: 25.1, preferredTimescale: 600),
                                     toleranceBefore: .zero, toleranceAfter: .zero)
        try await waitUntil("short incoming remains pending") { short.routePlayer.currentTime().seconds > 25.2 }
        check(!short.isMixingForTesting && short.currentTrack?.providerID == "short-A",
              "A two-second incoming clip does not start five seconds before the outgoing song ends")
        await short.routePlayer.seek(to: CMTime(seconds: 29.55, preferredTimescale: 600),
                                     toleranceBefore: .zero, toleranceAfter: .zero)
        try await waitUntil("short incoming overlaps") { short.isMixingForTesting }
        try await waitUntil("short incoming finishes its fade") { !short.isMixingForTesting }
        check(short.currentTrack?.providerID == "short-B" && short.routePlayer.currentTime().seconds < 2,
              "Overlap duration respects both tracks so a short incoming clip survives the fade")
        short.pause()

        let gate = QueueGate()
        let late = PlayerController(catalog: MusicCatalogService { request in
            if request.playbackID == "late-B" { _ = await gate.prepare([IntentFixture.snapshot("late-preload")]) }
            return audioURL
        }, library: LibraryCollectionStore())
        late.volume = 0
        let lateTracks = tracks(["late-A", "late-B", "late-C"])
        late.play(lateTracks[0], in: lateTracks, context: context)
        late.isAutomixEnabled = true
        try await ready(late)
        late.seek(12)
        try await waitUntil("preload resolver suspended") { await gate.hasEntered("late-preload") }
        late.play(lateTracks[2], context: context)
        try await ready(late)
        await gate.release("late-preload")
        await Task.yield()
        check(late.currentTrack?.providerID == "late-C" && !late.isAutomixPreparedForTesting
              && late.routePlayers.filter { $0.currentItem != nil }.count == 1,
              "A cancelled speculative provider response cannot replace a newer manual selection")
        late.pause()
    }
}
