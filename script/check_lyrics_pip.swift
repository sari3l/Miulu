import AVFoundation
import UIKit

@main
@MainActor
struct LyricsPictureInPictureChecks {
    static func main() async throws {
        let document = LyricsDocument.parse(
            original: "[00:05.00]永远永远手牵手\n[00:10.00]一步两步一起走",
            translated: "[00:05.00]Always walking hand in hand")
        func content(at time: Double, playing: Bool = true) -> LiveLyricsContent {
            LiveLyricsSnapshot(trackID: "test", title: "永远在身边", artist: "大嘴巴",
                               document: document, time: time, duration: 180,
                               isPlaying: playing, isPreparing: false,
                               isLoadingLyrics: false).content
        }
        func render(_ content: LiveLyricsContent, at time: Double) async -> CMSampleBuffer {
            guard let frame = await LyricsPictureInPictureRenderer.shared.sampleBuffer(
                content: content, at: CMTime(seconds: time, preferredTimescale: 600)) else {
                preconditionFailure("A lyric frame must render successfully")
            }
            let sample = frame.sampleBuffer
            precondition(CMSampleBufferIsValid(sample) && CMSampleBufferDataIsReady(sample))
            precondition(abs(CMSampleBufferGetPresentationTimeStamp(sample).seconds - time) < 0.001)
            let image = CMSampleBufferGetImageBuffer(sample)!
            precondition(CVPixelBufferGetWidth(image) == 640)
            precondition(CVPixelBufferGetHeight(image).isMultiple(of: 2))
            precondition(CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA)
            return sample
        }
        func pixels(_ sample: CMSampleBuffer) -> Data {
            let image = CMSampleBufferGetImageBuffer(sample)!
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            return Data(bytes: CVPixelBufferGetBaseAddress(image)!,
                        count: CVPixelBufferGetBytesPerRow(image) * CVPixelBufferGetHeight(image))
        }
        let first = await render(content(at: 5), at: 5)
        let next = await render(content(at: 10), at: 10)
        let paused = await render(content(at: 5, playing: false), at: 5)
        precondition(pixels(first) != pixels(next), "Changing the lyric must replace the image")
        precondition(pixels(first) == pixels(paused), "Pausing must retain the current text")
        let seekBack = await render(content(at: 5), at: 5)
        precondition(pixels(first) == pixels(seekBack),
                     "Seeking back must restore the earlier lyric without stale text")

        let image = CMSampleBufferGetImageBuffer(first)!
        let height = CVPixelBufferGetHeight(image)
        precondition(height <= 140, "Single-line lyrics must use a short floating window")
        let bytes = pixels(first)
        let stride = CVPixelBufferGetBytesPerRow(image)
        func visiblePixels(from start: Int, to end: Int) -> Int {
            var count = 0
            for y in start..<end {
                for x in 28..<612 where bytes[y * stride + x * 4] > 80 { count += 1 }
            }
            return count
        }
        let textRows = (0..<height).filter { visiblePixels(from: $0, to: $0 + 1) > 3 }
        var bands: [ClosedRange<Int>] = []
        for row in textRows {
            if let last = bands.last, row <= last.upperBound + 2 {
                bands[bands.count - 1] = last.lowerBound...row
            } else {
                bands.append(row...row)
            }
        }
        precondition(bands.count == 3, "Metadata, current lyric and translation must remain visible")
        precondition(bands[0].lowerBound <= 24 && height - bands[2].upperBound <= 24,
                     "Top and bottom whitespace must remain tight around the text")
        precondition(bands[2].lowerBound - bands[1].upperBound <= 20,
                     "Single-line lyrics must stack without a large empty gap")

        let longContent = LiveLyricsContent(trackID: "long", title: "Unicode",
            artist: "测试", lineID: "1", line: String(repeating: "歌词👨‍👩‍👧‍👦", count: 80),
            secondaryLine: "", isPlaying: true, isPreparing: false)
        _ = await render(longContent, at: 0)
        let shortContent = content(at: 5)
        let wrappedContent = LiveLyricsContent(trackID: shortContent.trackID,
            title: shortContent.title, artist: shortContent.artist, lineID: shortContent.lineID,
            line: "我们一起走过的每一段路都将成为永远珍藏在心里的回忆",
            secondaryLine: shortContent.secondaryLine, isPlaying: true, isPreparing: false)
        let wrapped = await render(wrappedContent, at: 5)
        precondition(CVPixelBufferGetHeight(CMSampleBufferGetImageBuffer(wrapped)!) > height,
                     "Wrapped lyrics must grow the canvas instead of clipping the current line")
        _ = await render(content(at: 0), at: 0)
        let bilingual = LiveLyricsContent(trackID: "bilingual", title: "The Telephone Call",
            artist: "Kraftwerk", lineID: "1",
            line: "Trying to get a connection on the telephone",
            secondaryLine: "只为在电话线两端 架起心与心的桥梁", isPlaying: true, isPreparing: false)
        let bilingualFrame = await render(bilingual, at: 5)
        let primaryBands = textBands(in: bilingualFrame, minimumBrightness: 210)
        precondition(primaryBands.count == 2,
                     "Long English must actually draw two lines, not reserve space then ellipsize one")
        let primaryWidths = primaryBands.map { textWidth(in: bilingualFrame, rows: $0, minimumBrightness: 210) }
        precondition(Double(primaryWidths.min()!) / Double(primaryWidths.max()!) > 0.55,
                     "Centered English must balance its lines instead of leaving one orphan word")
        let bilingualBands = textBands(in: bilingualFrame, minimumBrightness: 80)
        precondition(bilingualBands.count == 4, "Metadata, two original lines and translation must all be drawn")
        precondition(bilingualBands[3].lowerBound - bilingualBands[2].upperBound <= 20,
                     "Translation must follow the wrapped original without a reserved blank line")

        let longTranslation = LiveLyricsContent(trackID: "translation", title: "多语排版验证",
            artist: "示例", lineID: "2", line: "A quiet evening",
            secondaryLine: "夜色慢慢落在城市的窗前，我们沿着河岸走过一座桥，看见远处亮起的灯光",
            isPlaying: true, isPreparing: false)
        let translatedFrame = await render(longTranslation, at: 10)
        precondition(textBands(in: translatedFrame, minimumBrightness: 80).count == 4,
                     "A long translation must wrap onto two visible lines too")
        let monolingual = LiveLyricsContent(trackID: "mono", title: "多语排版验证",
            artist: "示例", lineID: "3", line: bilingual.line, secondaryLine: "",
            isPlaying: true, isPreparing: false)
        let monolingualFrame = await render(monolingual, at: 15)
        precondition(textBands(in: monolingualFrame, minimumBrightness: 80).count == 3,
                     "No translation must leave only metadata and the two original lines")
        precondition(CVPixelBufferGetHeight(CMSampleBufferGetImageBuffer(monolingualFrame)!)
                     < CVPixelBufferGetHeight(CMSampleBufferGetImageBuffer(bilingualFrame)!),
                     "An absent translation must not reserve empty height")
        let overflow = LiveLyricsContent(trackID: "overflow", title: "超长文本验证",
            artist: "示例", lineID: "4", line: String(repeating: "A quiet evening in the city ", count: 20),
            secondaryLine: String(repeating: "沿着河岸走过一座桥，看见远处亮起的灯光。", count: 20),
            isPlaying: true, isPreparing: false)
        let overflowFrame = await render(overflow, at: 20)
        precondition(textBands(in: overflowFrame, minimumBrightness: 80).count == 5,
                     "Overlong original and translation must each retain two complete visible lines")
        precondition(CVPixelBufferGetHeight(CMSampleBufferGetImageBuffer(overflowFrame)!) <= 220,
                     "Overlong text must stay within a compact bounded floating window")
        if CommandLine.arguments.count > 1 {
            let ciImage = CIImage(cvPixelBuffer: image)
            let context = CIContext()
            let cgImage = context.createCGImage(ciImage, from: ciImage.extent)!
            try UIImage(cgImage: cgImage).pngData()!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
            let directory = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
            for (name, sample) in [("bilingual-wrapped", bilingualFrame),
                                   ("translation-wrapped", translatedFrame),
                                   ("monolingual-wrapped", monolingualFrame),
                                   ("overflow-wrapped", overflowFrame)] {
                let image = CIImage(cvPixelBuffer: CMSampleBufferGetImageBuffer(sample)!)
                let cgImage = context.createCGImage(image, from: image.extent)!
                try UIImage(cgImage: cgImage).pngData()!.write(to: directory.appendingPathComponent("\(name).png"))
            }
        }
        try await verifyRenderScheduling(content: shortContent, sample: RenderedLyricsFrame(sampleBuffer: first))
        print("PASS: visible two-line English, two-line translation, no empty translation block and bounded multilingual overflow")
        verifyWorkerDoesNotNeedMainActor(content: shortContent)
        try await verifyPlaybackCommands()
        print("PASS: compact PiP frames, close lyric spacing, timestamps, visible Chinese/translation/metadata, pause, seek, line replacement and long Unicode lyrics")
    }

    private static func textBands(in sample: CMSampleBuffer, minimumBrightness: UInt8) -> [ClosedRange<Int>] {
        let image = CMSampleBufferGetImageBuffer(sample)!
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let bytes = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(image)
        var bands: [ClosedRange<Int>] = []
        for row in 0..<CVPixelBufferGetHeight(image) {
            let visible = (28..<612).filter { bytes[row * stride + $0 * 4] > minimumBrightness }.count
            guard visible > 3 else { continue }
            if let last = bands.last, row <= last.upperBound + 2 {
                bands[bands.count - 1] = last.lowerBound...row
            } else {
                bands.append(row...row)
            }
        }
        return bands
    }

    private static func textWidth(in sample: CMSampleBuffer, rows: ClosedRange<Int>, minimumBrightness: UInt8) -> Int {
        let image = CMSampleBufferGetImageBuffer(sample)!
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let bytes = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(image)
        let columns = (28..<612).filter { column in
            rows.contains { bytes[$0 * stride + column * 4] > minimumBrightness }
        }
        return (columns.last ?? 0) - (columns.first ?? 0) + 1
    }

    private static func verifyPlaybackCommands() async throws {
        let commands = LyricsPictureInPicturePlaybackCommands(pauseDelay: .milliseconds(20))
        var active = true
        var playing = true
        var applied: [Bool] = []
        func request(_ value: Bool) {
            commands.setPlaying(value, whileActive: { active }) { value in
                playing = value
                applied.append(value)
            }
        }
        func settle() async throws { try await Task.sleep(for: .milliseconds(60)) }

        // System close: pause can arrive before willStop.
        request(false)
        active = false
        commands.cancelPendingCommand()
        try await settle()
        precondition(playing && applied.isEmpty, "Closing PiP must never interrupt music")

        // App close: stop precedes late AVKit transport callbacks.
        request(false)
        request(true)
        try await settle()
        precondition(playing && applied.isEmpty, "Late close callbacks cannot control playback")

        active = true
        request(false)
        try await settle()
        precondition(!playing && applied == [false], "The PiP pause button must still work")
        active = false
        commands.cancelPendingCommand()
        request(true)
        try await settle()
        precondition(!playing && applied == [false], "Closing paused lyrics must not resume music")

        active = true
        request(true)
        precondition(playing && applied == [false, true], "The PiP play button resumes immediately")
        request(false)
        request(true)
        try await settle()
        precondition(playing && applied == [false, true, true], "Play invalidates a pending pause")

        applied.removeAll()
        request(false)
        active = false
        commands.cancelPendingCommand()
        active = true
        try await settle()
        precondition(playing && applied.isEmpty, "Reopening cannot revive the previous session's pause")

        request(false)
        active = false
        try await settle()
        precondition(playing && applied.isEmpty, "Check actual PiP activity again before pausing")

        active = true
        request(false)
        commands.cancelPendingCommand() // An external playback command takes precedence.
        try await settle()
        precondition(playing && applied.isEmpty, "A stale PiP pause cannot override another playback action")
        print("PASS: PiP close-before-pause, pause-before-close, paused close, play/pause, reopening and external transport cancellation")
    }

    private static func verifyWorkerDoesNotNeedMainActor(content: LiveLyricsContent) {
        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            let frame = await LyricsPictureInPictureRenderer.shared.sampleBuffer(content: content, at: .zero)
            precondition(frame != nil)
            finished.signal()
        }
        // Deliberately occupy MainActor. A renderer accidentally isolated to UI
        // cannot finish, so this exercises the real actor hop rather than a mock.
        precondition(finished.wait(timeout: .now() + 10) == .success,
                     "PiP bitmap rendering must make progress without MainActor")
    }

    private static func verifyRenderScheduling(content: LiveLyricsContent, sample: RenderedLyricsFrame) async throws {
        let gate = DelayedLyricsFrames()
        let scheduler = LyricsPictureInPictureFrameScheduler { _, time in
            await gate.result(for: Int(time.seconds))
        }
        var published: [Int] = []
        scheduler.submit(content: content, at: CMTime(seconds: 1, preferredTimescale: 600)) { _ in
            published.append(1)
        }
        try await waitUntil { await gate.isWaiting(1) }
        scheduler.submit(content: content, at: CMTime(seconds: 2, preferredTimescale: 600)) { frame in
            precondition(frame != nil)
            published.append(2)
        }
        try await waitUntil { await gate.isWaiting(2) }
        await gate.finish(2, frame: sample)
        try await waitUntil { published == [2] }
        // A failed old draw must neither replace the latest text nor stop PiP.
        await gate.finish(1, frame: nil)
        try await waitUntil { await gate.hasReturned(1) }
        try await Task.sleep(for: .milliseconds(10))
        precondition(published == [2], "A late old song or backward seek cannot publish")

        scheduler.submit(content: content, at: CMTime(seconds: 3, preferredTimescale: 600)) { _ in
            published.append(3)
        }
        try await waitUntil { await gate.isWaiting(3) }
        scheduler.cancel() // stop, transition, timeout or source disappearance
        await gate.finish(3, frame: sample)
        try await waitUntil { await gate.hasReturned(3) }
        try await Task.sleep(for: .milliseconds(10))
        precondition(published == [2], "Stopping must discard a draw already in progress")

        scheduler.submit(content: content, at: CMTime(seconds: 4, preferredTimescale: 600)) { _ in
            published.append(4)
        }
        try await waitUntil { await gate.isWaiting(4) }
        await gate.finish(4, frame: sample)
        try await waitUntil { published == [2, 4] }
        print("PASS: real PiP worker isolation; delayed failure/newer seek, stop cancellation and restart publication")
    }

    private static func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await condition()) {
            precondition(ContinuousClock.now < deadline, "Asynchronous frame check timed out")
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}

private actor DelayedLyricsFrames {
    private var pending: [Int: CheckedContinuation<RenderedLyricsFrame?, Never>] = [:]
    private var returned = Set<Int>()

    func result(for id: Int) async -> RenderedLyricsFrame? {
        let frame = await withCheckedContinuation { pending[id] = $0 }
        returned.insert(id)
        return frame
    }

    func isWaiting(_ id: Int) -> Bool { pending[id] != nil }
    func hasReturned(_ id: Int) -> Bool { returned.contains(id) }
    func finish(_ id: Int, frame: RenderedLyricsFrame?) { pending.removeValue(forKey: id)?.resume(returning: frame) }
}
