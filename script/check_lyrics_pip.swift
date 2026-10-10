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
        if CommandLine.arguments.count > 1 {
            let ciImage = CIImage(cvPixelBuffer: image)
            let context = CIContext()
            let cgImage = context.createCGImage(ciImage, from: ciImage.extent)!
            try UIImage(cgImage: cgImage).pngData()!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        try await verifyRenderScheduling(content: shortContent, sample: RenderedLyricsFrame(sampleBuffer: first))
        verifyWorkerDoesNotNeedMainActor(content: shortContent)
        print("PASS: compact PiP frames, close lyric spacing, timestamps, visible Chinese/translation/metadata, pause, seek, line replacement and long Unicode lyrics")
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
