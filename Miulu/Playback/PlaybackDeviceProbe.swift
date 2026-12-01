#if MIULU_PLAYBACK_DEVICE_TEST && os(iOS)
import AVFoundation
import SwiftData
import SwiftUI
import UIKit

/// Compiled only by the explicit physical-device regression build. Uses the
/// production controller/audio session and a separate in-memory library.
@MainActor struct PlaybackDeviceProbeView: View {
    @State private var probe = PlaybackDeviceProbe()
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("播放真机验证").font(.title)
                Text(probe.stage).font(.headline)
                ForEach(Array(probe.lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption.monospaced())
                }
            }.padding()
        }.task { await probe.run() }
    }
}

private actor DevicePlaybackSource: MusicCatalogSourceService, MusicOfficialPlaybackService, MusicOfficialLyricsService {
    let source: CatalogSource = .qq
    let audioURL: URL
    var searchCount = 0
    init(audioURL: URL) { self.audioURL = audioURL }
    func search(_ query: String, page: Int, limit: Int) async throws -> [MusicTrackSnapshot] {
        searchCount += 1
        let batch = searchCount
        try await Task.sleep(for: .milliseconds(200))
        return (0..<8).map { index in
            MusicTrackSnapshot(source: .qq, catalogID: "device-auto-\(batch)-\(index)",
                playbackID: "device-auto-\(batch)-\(index)", title: "Device recommendation \(batch)-\(index)",
                artists: ["Device fixture"], album: "Device fixture", pictureID: nil, lyricID: nil, duration: 12)
        }
    }
    func streamURL(for request: CatalogPlaybackRequest) async throws -> URL { audioURL }
    func lyrics(for request: CatalogLyricsRequest) async throws -> SourceLyrics {
        SourceLyrics(original: "[00:00.00]Device playback fixture", translated: nil, provenance: .official)
    }
}

@Observable @MainActor final class PlaybackDeviceProbe {
    private(set) var stage = "准备"
    private(set) var lines: [String] = []
    private var started = false
    private var activePlayer: PlayerController?
    private var samples: [Sample] = []
    private var checks: [Check] = []
    private let reportURL = URL.documentsDirectory.appendingPathComponent("playback-device-report.json")
    nonisolated struct Check: Codable { let name: String; let passed: Bool }
    nonisolated struct Sample: Codable {
        let phase: String
        let track: String
        let incomingTime: Double
        let outgoingTime: Double
        let incomingGain: Float
        let outgoingGain: Float
        let incomingRate: Float
        let outgoingRate: Float
        let state: Int
    }
    nonisolated struct Report: Codable {
        let completed: Bool
        let system: String
        let model: String
        let route: [String]
        let sampleRate: Double
        let checks: [Check]
        let samples: [Sample]
        let error: String?
    }
    private struct ProbeError: LocalizedError {
        let label: String
        var errorDescription: String? { label }
    }
    private func check(_ value: Bool, _ name: String) throws {
        checks.append(Check(name: name, passed: value))
        let message = "\(value ? "PASS" : "FAIL") \(name)"
        lines.append(message)
        print("DEVICE_PLAYBACK_PROBE \(message)")
        save(completed: false, error: nil)
        if !value { throw ProbeError(label: name) }
    }
    private func wait(_ label: String, seconds: Double = 12, until predicate: () -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(seconds)
        while !predicate() {
            if Date.now >= deadline { throw ProbeError(label: "timeout: \(label)") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
    private func ready(_ p: PlayerController) async throws {
        try await wait("audible \(p.currentTrack?.providerID ?? "nil")") {
            p.isPlaybackActive && p.routePlayer.currentTime().seconds > 0.1
        }
    }
    private func sample(_ p: PlayerController, phase: String) {
        let a = p.routePlayer
        let b = p.routePlayers.first { $0 !== a }!
        let aTime = a.currentTime().seconds, bTime = b.currentTime().seconds
        samples.append(Sample(phase: phase, track: p.currentTrack?.providerID ?? "nil",
            incomingTime: aTime.isFinite ? aTime : 0, outgoingTime: bTime.isFinite ? bTime : 0,
            incomingGain: a.volume, outgoingGain: b.volume, incomingRate: a.rate, outgoingRate: b.rate,
            state: UIApplication.shared.applicationState.rawValue))
    }
    private func save(completed: Bool, error: String?) {
        let session = AVAudioSession.sharedInstance()
        let report = Report(completed: completed, system: UIDevice.current.systemVersion,
            model: UIDevice.current.model, route: session.currentRoute.outputs.map { $0.portType.rawValue },
            sampleRate: session.sampleRate, checks: checks, samples: samples, error: error)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) { try? data.write(to: reportURL, options: .atomic) }
    }
    func run() async {
        guard !started else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            activePlayer?.pause()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        do {
            let audioURL = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-device-fixture.wav")
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 576_000)!
            buffer.frameLength = buffer.frameCapacity
            // Quiet generated audio exercises the hardware render path without
            // downloading music or adding fixtures to the user's library.
            for i in 0..<Int(buffer.frameLength) {
                buffer.floatChannelData![0][i] = Float(sin(Double(i) * 2 * .pi * 330 / 48_000)) * 0.01
            }
            try AVAudioFile(forWriting: audioURL, settings: format.settings).write(from: buffer)
            let source = DevicePlaybackSource(audioURL: audioURL)
            let registry = MusicSourceRegistry(services: [.qq: source])
            let container = try ModelContainer(for: Schema(MiuluSchema.models),
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let context = ModelContext(container)
            LibraryPersistence.configure(context)
            let p = PlayerController(catalog: MusicCatalogService(registry: registry),
                library: LibraryCollectionStore(registry: registry), randomQueueOffset: { $0 - 1 })
            activePlayer = p
            p.volume = 0.5
            func tracks(_ ids: [String], source: CatalogSource = .qq) -> [Track] {
                ids.map { id in
                    Track(source: id.hasPrefix("bad") ? .mock : source, providerID: id, playbackID: id, name: id,
                        artistNames: ["Device fixture"], duration: 12,
                        streamURL: id.hasPrefix("bad") ? nil : audioURL.absoluteString)
                }
            }
            func play(_ ids: [String]) {
                let queue = tracks(ids)
                p.play(queue[0], in: queue, context: context)
            }
            stage = "iOS 音频会话、随机与手动优先"
            play(["A", "B", "C", "D"])
            try await ready(p)
            try check(AVAudioSession.sharedInstance().category == .playback, "iOS playback audio session active")
            p.isShuffled = true
            p.next()
            try await ready(p)
            try check(p.currentTrack?.providerID == "D" && p.upcoming.map(\.providerID) == ["B", "C"], "shuffle consumes only pending D")
            p.repeatMode = .one
            p.next()
            try await ready(p)
            try check(p.currentTrack?.providerID == "C", "manual next bypasses repeat-one")
            p.seek(5)
            p.previous()
            try await ready(p)
            try check(p.currentTrack?.providerID == "D", "previous follows actual history beyond three seconds")
            p.next()
            try await ready(p)
            try check(p.currentTrack?.providerID == "C", "next returns to the occurrence left by previous")

            stage = "自然单曲循环与列表循环"
            p.isShuffled = false
            let originalItem = p.routePlayer.currentItem
            p.seek(11.4)
            try await wait("natural repeat-one restarts") { p.currentTime < 1 && p.routePlayer.currentTime().seconds < 1 }
            try await ready(p)
            try check(p.currentTrack?.providerID == "C" && p.routePlayer.currentItem === originalItem, "real end-of-item repeats one without consuming queue")
            p.repeatMode = .all
            play(["loop-A", "loop-B"])
            p.next(); try await ready(p)
            p.seek(11.4)
            try await wait("natural repeat-all refills") { p.currentTrack?.providerID == "loop-A" }
            try await ready(p)
            try check(p.upcoming.map(\.providerID) == ["loop-B"], "real end-of-item rebuilds cycle history")

            stage = "连续不可播放歌曲与失败停止"
            p.repeatMode = .one
            play(["bad-1", "bad-2", "good"])
            try await wait("failed sources skipped") { p.currentTrack?.providerID == "good" }
            try await ready(p)
            try check(p.playbackError == nil && p.queueIndex == 2, "exhausted source plans skip consecutive bad songs")
            p.repeatMode = .all
            play(["bad-3", "bad-4"])
            try await wait("all unavailable stop") { p.currentTrack?.providerID == "bad-4" && !p.isPlaying && !p.isResolving }
            try check(p.playbackError != nil, "all unavailable stops despite repeat-all")

            stage = "Autoplay 批量填充与持续补充"
            let accounts = MusicAccountStore(registry: registry)
            let seed = tracks(["auto-seed"], source: .qq)[0]
            p.play(seed, context: context)
            try await ready(p)
            p.setAutoplayEnabled(true, context: context, accounts: accounts)
            try await wait("autoplay batch") { p.autoplayQueue.count == 8 && !p.isLoadingAutoplay }
            p.next(); try await ready(p)
            try check(p.currentTrack?.providerID == "device-auto-1-0" && p.upcoming.count == 7, "autoplay appends batch ahead of repeat-all")
            p.next(); p.next(); p.next()
            try await ready(p)
            try await wait("autoplay refill") { p.autoplayQueue.count == 8 && !p.isLoadingAutoplay }
            try check(p.upcoming.count == 4, "autoplay replenishes without dropping pending music")
            p.setAutoplayEnabled(false, context: context, accounts: accounts)

            stage = "Automix 双路时钟与音量曲线"
            p.repeatMode = .off
            p.isAutomixEnabled = true
            play(["mix-A", "mix-B", "mix-C"])
            try await ready(p)
            try await wait("preroll ready") { p.isAutomixPreparedForTesting }
            let outgoing = p.routePlayer
            await outgoing.seek(to: CMTime(seconds: 9.1, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            try await wait("overlap active") { p.isMixingForTesting && p.routePlayer !== outgoing && p.currentTime > 0.15 }
            try check(outgoing.rate > 0 && p.routePlayer.rate > 0, "both physical-device AVPlayers advance during overlap")
            while p.isMixingForTesting {
                sample(p, phase: "foreground-crossfade")
                try await Task.sleep(for: .milliseconds(50))
            }
            let fade = samples.filter { $0.phase == "foreground-crossfade" }
            try check(fade.count > 10 && fade.first!.incomingGain < fade.last!.incomingGain
                      && fade.first!.outgoingGain > fade.last!.outgoingGain, "recorded gain curves fade in and out")
            try check(outgoing.currentItem == nil && abs(p.routePlayer.volume - 0.5) < 0.001, "outgoing player released after fade")

            for action in ["next", "previous", "pause", "seek"] {
                stage = "Automix 中断：\(action)"
                play(["interrupt-A", "interrupt-B", "interrupt-C"])
                try await ready(p)
                try await wait("interruption preroll") { p.isAutomixPreparedForTesting }
                await p.routePlayer.seek(to: CMTime(seconds: 9.1, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                try await wait("interruption overlap") { p.isMixingForTesting }
                switch action {
                case "next": p.next()
                case "previous": p.previous()
                case "pause": p.pause()
                default: p.seek(4)
                }
                try check(!p.isMixingForTesting && p.routePlayers.filter { $0.rate > 0 }.count <= 1,
                          "\(action) cancels overlap immediately")
                if action == "pause" {
                    try check(p.routePlayers.allSatisfy { $0.rate == 0 }, "pause silences both engines")
                } else {
                    try await ready(p)
                    let expected = action == "next" ? "interrupt-C" : action == "previous" ? "interrupt-A" : "interrupt-B"
                    try check(p.currentTrack?.providerID == expected && p.routePlayers.filter { $0.rate > 0 }.count == 1,
                              "\(action) preserves the selected song with one advancing player")
                }
            }
            p.pause()
            stage = "验证完成"
            save(completed: true, error: nil)
            print("DEVICE_PLAYBACK_PROBE COMPLETE \(checks.count)")
        } catch {
            stage = "验证失败：\(error.localizedDescription)"
            lines.append(stage)
            print("DEVICE_PLAYBACK_PROBE ERROR \(error.localizedDescription)")
            save(completed: true, error: error.localizedDescription)
        }
    }
}
#endif
