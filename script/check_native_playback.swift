import AVFoundation
import Foundation
import SwiftData

@MainActor
final class NativePlaybackFixture: PlaybackEngine {
    let kind = PlaybackEngineKind.appleMusic
    var isPrepared = false
    var onEvent: ((PlaybackEngineEvent) -> Void)?
    var isPlaying = false
    var prepareCount = 0
    var playCount = 0
    var completedPlays = 0
    var stopCount = 0
    var time: TimeInterval = 0
    var blockPrepare = false
    var blockPlay = false
    var prepareError: Error?
    var playError: Error?
    var prepareGate: CheckedContinuation<Void, Never>?
    var playGate: CheckedContinuation<Void, Never>?

    func prepare(_ resource: PlaybackResource) async throws {
        prepareCount += 1
        if blockPrepare { await withCheckedContinuation { prepareGate = $0 } }
        if let prepareError { throw prepareError }
        isPrepared = true
        time = 0
    }
    func play() async throws {
        playCount += 1
        if blockPlay { await withCheckedContinuation { playGate = $0 } }
        if let playError { throw playError }
        isPlaying = true
        completedPlays += 1
        onEvent?(.progress(time: time, duration: 30, isPlaying: true))
    }
    func pause() {
        isPlaying = false
        onEvent?(.progress(time: time, duration: 30, isPlaying: false))
    }
    func stop() { stopCount += 1; isPrepared = false; isPlaying = false }
    func seek(to time: TimeInterval) {
        self.time = time
        onEvent?(.progress(time: time, duration: 30, isPlaying: isPlaying))
    }
}

@MainActor extension PlaybackIntentProbe {
    static func nativePlaybackDispatch() async throws {
        // Real AVPlayer + production controller/dispatcher; only MusicKit and catalog I/O are fake.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-native-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("silence.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240_000)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(repeating: 0, count: Int(buffer.frameLength))
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let oldChannels = UnlockChannelStore.shared.enabledChannels
        UnlockChannelStore.shared.enabledChannels = []
        defer { UnlockChannelStore.shared.enabledChannels = oldChannels }
        func track(_ id: String, source: CatalogSource) -> Track {
            Track(source: source, providerID: id, playbackID: id, name: id,
                  artistNames: ["Native fixture"], duration: 30)
        }
        func controller(_ native: NativePlaybackFixture) -> PlayerController {
            let result = PlayerController(catalog: MusicCatalogService(sources: [.qq, .appleMusic]) { _ in url },
                library: LibraryCollectionStore(), playback: PlaybackDispatcher(appleMusic: native))
            result.volume = 0
            return result
        }
        func urlReady(_ p: PlayerController) async throws {
            try await waitUntil("URL ready after native handoff") {
                p.activeEngineKind == .audioURL && p.routePlayer.currentItem?.status == .readyToPlay && !p.isResolving
            }
        }

        let native = NativePlaybackFixture()
        let p = controller(native)
        let queue = [track("apple-A", source: .appleMusic), track("qq-B", source: .qq), track("apple-C", source: .appleMusic)]
        p.play(queue[0], in: queue, context: context)
        try await waitUntil("native initial play") { p.isPlaybackActive }
        check(p.activeEngineKind == .appleMusic && p.routePlayer.currentItem == nil,
              "Apple catalog item is played natively without an AVPlayer URL")
        check(p.canSeek && p.playbackProvenance == "Apple Music", "native playback exposes seek and provenance")
        p.pause()
        p.seek(8)
        check(!native.isPlaying && p.currentTime == 8 && native.time == 8, "native pause and seek use the active engine")
        p.resume()
        try await waitUntil("native resume") { native.playCount == 2 && native.isPlaying }
        check(native.prepareCount == 1, "native resume reuses the prepared catalog item")
        native.onEvent?(.pausedExternally)
        check(!p.isPlaying && !native.isPlaying, "external native pause updates Miulu's transport intent")
        p.resume()
        try await waitUntil("resume after external pause") { native.playCount == 3 && native.isPlaying }
        p.repeatMode = .one
        native.onEvent?(.ended)
        try await waitUntil("native repeat one") { native.playCount == 4 }
        check(p.currentTrack?.providerID == "apple-A" && p.queueIndex == 0 && native.time == 0,
              "Miulu owns native repeat-one without consuming the mixed queue")
        p.repeatMode = .off
        let staleEvent = native.onEvent
        native.onEvent?(.ended)
        try await urlReady(p)
        check(p.currentTrack?.providerID == "qq-B" && !native.isPlaying && native.stopCount > 0,
              "native end hands off to real AVPlayer and stops MusicKit")
        staleEvent?(.ended)
        staleEvent?(.failed("stale failure"))
        staleEvent?(.progress(time: 29, duration: 30, isPlaying: true))
        check(p.currentTrack?.providerID == "qq-B" && p.playbackError == nil,
              "stale native progress/end/failure cannot change the URL session")
        p.next()
        try await waitUntil("URL to native") { p.currentTrack?.providerID == "apple-C" && p.isPlaybackActive }
        check(p.routePlayers.allSatisfy { $0.currentItem == nil }, "URL-to-native handoff clears both AVPlayer items")
        native.onEvent?(.ended)
        check(!p.isPlaying && p.currentTrack?.providerID == "apple-C", "native queue exhaustion stops at the final item")

        let pending = NativePlaybackFixture()
        pending.blockPrepare = true
        let paused = controller(pending)
        paused.play(track("pending", source: .appleMusic), context: context)
        try await waitUntil("native preparation blocked") { pending.prepareGate != nil }
        paused.pause()
        pending.prepareGate?.resume()
        await paused.waitForResolutionForTesting()
        check(!paused.isPlaying && pending.playCount == 0, "Pause during native preparation prevents late auto-play")
        paused.resume()
        try await waitUntil("resume after pending native load") { pending.isPlaying }
        check(pending.prepareCount == 1, "paused native preparation stays reusable")
        paused.pause()

        let suite = "miulu-native-experiments-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let experiments = MusicExperimentStore(defaults: defaults)
        let access = experiments.access
        let gatedNative = NativePlaybackFixture()
        let gatedPlayer = PlayerController(catalog: MusicCatalogService(sources: [.appleMusic],
            isSourceEnabled: { _ in access.isEnabled(.appleMusic) }, stream: { _ in url }),
            library: LibraryCollectionStore(), playback: PlaybackDispatcher(appleMusic: gatedNative))
        experiments.onChange = { experiment in
            if !experiments.appleMusicEnabled { gatedPlayer.disableExperimentalPlayback(experiment) }
        }
        gatedPlayer.play(track("labs-closed", source: .appleMusic), context: context)
        await gatedPlayer.waitForResolutionForTesting()
        check(gatedNative.prepareCount == 0 && !gatedPlayer.isPlaying, "Closed Labs never prepares MusicKit playback")
        experiments.setEnabled(true, for: .appleMusic)
        gatedPlayer.play(track("labs-open", source: .appleMusic), context: context)
        try await waitUntil("Labs native playback started") { gatedNative.isPlaying }
        let closedLabsEvent = gatedNative.onEvent
        experiments.setEnabled(false, for: .appleMusic)
        check(!gatedPlayer.isPlaying && gatedPlayer.activeEngineKind == nil && !gatedNative.isPlaying,
              "Closing Labs stops active Apple playback immediately")
        closedLabsEvent?(.progress(time: 20, duration: 30, isPlaying: true))
        gatedPlayer.resume()
        await gatedPlayer.waitForResolutionForTesting()
        check(gatedNative.prepareCount == 1 && !gatedNative.isPlaying && !gatedPlayer.isPlaying,
              "Stale callbacks and Resume cannot bypass closed Apple Labs")

        let loadingNative = NativePlaybackFixture()
        loadingNative.blockPrepare = true
        let loadingPlayer = controller(loadingNative)
        loadingPlayer.play(track("labs-pending", source: .appleMusic), context: context)
        try await waitUntil("Labs native preparation pending") { loadingNative.prepareGate != nil }
        loadingPlayer.disableExperimentalPlayback(.appleMusic)
        loadingNative.prepareGate?.resume()
        try await waitUntil("disabled native preparation stopped") { loadingNative.stopCount >= 2 }
        check(!loadingPlayer.isPlaying && loadingPlayer.activeEngineKind == nil && loadingNative.playCount == 0,
              "Closing Labs during native preparation prevents late auto-play")

        let rejected = NativePlaybackFixture()
        rejected.prepareError = AppleMusicAccessError.subscriptionRequired
        let fallback = controller(rejected)
        let failingQueue = [track("rejected", source: .appleMusic), track("after-denial", source: .qq)]
        fallback.play(failingQueue[0], in: failingQueue, context: context)
        try await urlReady(fallback)
        check(fallback.currentTrack?.providerID == "after-denial" && rejected.prepareCount == 1,
              "native authorization/subscription failure uses the finite failure policy")
        fallback.pause()

        let delayed = NativePlaybackFixture()
        delayed.blockPrepare = true
        let dispatch = PlaybackDispatcher(appleMusic: delayed)
        var deliveredEvents = 0
        dispatch.onEvent = { _ in deliveredEvents += 1 }
        let loading = Task { try await dispatch.prepare(.appleMusic(songID: "slow")) }
        try await waitUntil("dispatcher delayed load") { delayed.prepareGate != nil }
        let lateEvent = delayed.onEvent
        dispatch.activateAudioPlayer()
        delayed.prepareGate?.resume()
        do { try await loading.value; check(false, "superseded native load is cancelled") }
        catch is CancellationError { check(true, "superseded native load is cancelled") }
        lateEvent?(.ended)
        check(dispatch.activeKind == .audioURL && deliveredEvents == 0,
              "late native preparation cannot replace a newer audio session")

        let slowPlay = NativePlaybackFixture()
        slowPlay.blockPlay = true
        let transport = PlaybackDispatcher(appleMusic: slowPlay)
        try await transport.prepare(.appleMusic(songID: "slow-play"))
        transport.play()
        try await waitUntil("delayed native play entered") { slowPlay.playGate != nil }
        transport.pause()
        slowPlay.playGate?.resume()
        try await waitUntil("cancelled play settled") { slowPlay.completedPlays == 1 && !slowPlay.isPlaying }
        check(!slowPlay.isPlaying, "late async Play cannot undo Pause")
        transport.stop()
        let switchedPlay = NativePlaybackFixture()
        switchedPlay.blockPlay = true
        let switched = PlaybackDispatcher(appleMusic: switchedPlay)
        try await switched.prepare(.appleMusic(songID: "switch-during-play"))
        switched.play()
        try await waitUntil("native Play pending at switch") { switchedPlay.playGate != nil }
        switched.activateAudioPlayer()
        switchedPlay.playGate?.resume()
        try await waitUntil("old native Play stopped") { switchedPlay.completedPlays == 1 && !switchedPlay.isPlaying }
        check(switched.activeKind == .audioURL && !switchedPlay.isPlaying,
              "a late native Play completion cannot restart audio after switching to AVPlayer")
        switched.stop()
        dispatch.stop()
        log("PASS native playback dispatcher scenarios")
    }
}
