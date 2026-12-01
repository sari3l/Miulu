#if os(iOS)
import AVKit
import Observation
import OSLog
import SwiftUI

/// Owned by playback, so leaving the full-screen player does not end PiP.
@MainActor @Observable
final class LyricsPictureInPictureController: NSObject {
    private(set) var isActive = false
    private(set) var isStarting = false
    private(set) var isStopping = false
    let isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    var errorMessage: String?

    @ObservationIgnored private weak var player: PlayerController?
    @ObservationIgnored private var pictureInPicture: AVPictureInPictureController?
    @ObservationIgnored private var possibleObservation: NSKeyValueObservation?
    @ObservationIgnored private var startupTask: Task<Void, Never>?
    @ObservationIgnored private var waitingForPossible = false
    @ObservationIgnored private var wantsPictureInPicture = false
    @ObservationIgnored private var hasPreparedFrame = false
    @ObservationIgnored private var isAnimatingTransition = false
    @ObservationIgnored private var content: LiveLyricsContent?
    @ObservationIgnored private var timebase: CMTimebase?
    @ObservationIgnored private var playbackTime: TimeInterval = 0
    @ObservationIgnored private var playbackDuration: TimeInterval = 0
    @ObservationIgnored private var playbackIsPlaying = false
    @ObservationIgnored private let frameScheduler = LyricsPictureInPictureFrameScheduler()
    @ObservationIgnored private let playbackCommands = LyricsPictureInPicturePlaybackCommands()
    @ObservationIgnored let sourceView = LyricsPictureInPictureSourceView()

    override init() {
        super.init()
        var timebase: CMTimebase?
        if CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                                          sourceClock: CMClockGetHostTimeClock(),
                                          timebaseOut: &timebase) == noErr {
            self.timebase = timebase
            sourceView.displayLayer.controlTimebase = timebase
        }
        sourceView.onAttached = { [weak self] in self?.prepareController() }
    }

    func connect(to player: PlayerController) {
        self.player = player
    }

    func update(_ snapshot: LiveLyricsSnapshot?, time: TimeInterval = 0,
                duration: TimeInterval = 0, isPlaying: Bool = false, force: Bool = false) {
        let changed = content != snapshot?.content
        content = snapshot?.content
        guard content != nil else {
            stop()
            return
        }
        synchronizePlayback(time: time, duration: duration, isPlaying: isPlaying)
        if (isStarting || isActive) && (changed || force) { render() }
    }

    func synchronizePlayback(time: TimeInterval, duration: TimeInterval, isPlaying: Bool) {
        playbackTime = time.isFinite ? max(0, time) : 0
        let duration = duration.isFinite ? max(0, duration) : 0
        let stateChanged = playbackIsPlaying != isPlaying || playbackDuration != duration
        if playbackIsPlaying != isPlaying { playbackCommands.cancelPendingCommand() }
        playbackDuration = duration
        playbackIsPlaying = isPlaying
        if let timebase {
            let clockTime = CMTimebaseGetTime(timebase).seconds
            if !clockTime.isFinite || abs(clockTime - playbackTime) > 0.25 || stateChanged {
                CMTimebaseSetTime(timebase, time: CMTime(seconds: playbackTime, preferredTimescale: 600))
            }
            if stateChanged { CMTimebaseSetRate(timebase, rate: isPlaying ? 1 : 0) }
        }
        if stateChanged { pictureInPicture?.invalidatePlaybackState() }
    }

    func toggle() {
        guard !isStopping else { return }
        if isActive || isStarting {
            stop()
            return
        }
        guard isSupported, content != nil, player?.currentTrack != nil else { return }
        errorMessage = nil
        prepareController()
        guard pictureInPicture != nil else {
            errorMessage = "画中画暂时不可用，请重新打开播放器后再试。"
            return
        }
        isStarting = true
        wantsPictureInPicture = true
        waitingForPossible = true
        render()
        pictureInPicture?.invalidatePlaybackState()
        startIfPossible()
        startupTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, isStarting else { return }
            stop()
            errorMessage = "暂时无法开启悬浮歌词，请在歌曲开始播放后重试。"
        }
    }

    func stop() {
        playbackCommands.cancelPendingCommand()
        frameScheduler.cancel()
        hasPreparedFrame = false
        startupTask?.cancel()
        startupTask = nil
        waitingForPossible = false
        wantsPictureInPicture = false
        isStarting = false
        // Cancelling an in-flight start still has to wait for AVKit's callback.
        if isAnimatingTransition { isStopping = true }
        if pictureInPicture?.isPictureInPictureActive == true {
            isStopping = true
            isAnimatingTransition = true
            pictureInPicture?.stopPictureInPicture()
        }
    }

    private func prepareController() {
        guard pictureInPicture == nil, isSupported, sourceView.window != nil else { return }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: sourceView.displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.requiresLinearPlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        pictureInPicture = controller
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.startIfPossible() }
        }
    }

    private func startIfPossible() {
        guard waitingForPossible, hasPreparedFrame, let pictureInPicture,
              pictureInPicture.isPictureInPicturePossible else { return }
        waitingForPossible = false
        pictureInPicture.startPictureInPicture()
    }

    private func render() {
        // Keep the source image and aspect ratio stable while AVKit animates
        // its snapshot during either transition.
        guard wantsPictureInPicture, !isAnimatingTransition, !isStopping, let content else {
            frameScheduler.cancel()
            return
        }
        let time = timebase.map { CMTimebaseGetTime($0) }
            ?? CMTime(seconds: playbackTime, preferredTimescale: 600)
        hasPreparedFrame = false
        frameScheduler.submit(content: content, at: time) { [weak self] frame in
            guard let self, !self.isAnimatingTransition, !self.isStopping,
                  self.wantsPictureInPicture, self.content == content else { return }
            guard let frame else {
                self.stop()
                self.errorMessage = "无法绘制悬浮歌词，请重试。"
                return
            }
            let renderer = self.sourceView.displayLayer.sampleBufferRenderer
            // A seek can move backwards; discard queued frames before replacing text.
            renderer.flush()
            renderer.enqueue(frame.sampleBuffer)
            self.hasPreparedFrame = true
            self.startIfPossible()
        }
    }
}

extension LyricsPictureInPictureController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        frameScheduler.cancel()
        isAnimatingTransition = true
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        // A close, playback failure or timeout may arrive while AVKit starts.
        guard wantsPictureInPicture, content != nil else {
            isStopping = true
            pictureInPictureController.stopPictureInPicture()
            return
        }
        startupTask?.cancel()
        startupTask = nil
        isStarting = false
        isActive = true
        isAnimatingTransition = false
        render()
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        playbackCommands.cancelPendingCommand()
        frameScheduler.cancel()
        isStopping = true
        isAnimatingTransition = true
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        playbackCommands.cancelPendingCommand()
        frameScheduler.cancel()
        isActive = false
        isStarting = false
        isStopping = false
        isAnimatingTransition = false
        waitingForPossible = false
        wantsPictureInPicture = false
        hasPreparedFrame = false
        startupTask?.cancel()
        startupTask = nil
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        stop()
        isActive = false
        isStopping = false
        isAnimatingTransition = false
        errorMessage = "无法启动歌词画中画，请稍后重试。"
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "Miulu", category: "LyricsPiP")
            .error("PiP failed to start: \(error.localizedDescription, privacy: .public)")
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        playbackCommands.cancelPendingCommand()
        isStopping = true
        player?.presentNowPlaying()
        completionHandler(player != nil)
    }
}

extension LyricsPictureInPictureController: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        playbackCommands.setPlaying(playing, whileActive: { [weak self, weak pictureInPictureController] in
            guard let self else { return false }
            return self.wantsPictureInPicture && self.isActive && !self.isStopping
                && !self.isAnimatingTransition
                && pictureInPictureController?.isPictureInPictureActive == true
        }, apply: { [weak self] playing in
            if playing { self?.player?.resume() } else { self?.player?.pause() }
        })
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        guard content != nil else { return .invalid }
        return CMTimeRange(start: .zero,
                           duration: playbackDuration > 0
                           ? CMTime(seconds: max(playbackDuration, playbackTime + 1), preferredTimescale: 600)
                           : .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        !playbackIsPlaying
    }

    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        // Re-render the content-sized canvas when the system resizes the window.
        render()
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        if skipInterval.seconds.isFinite { player?.seek(playbackTime + skipInterval.seconds) }
        completionHandler()
    }
}

final class LyricsPictureInPictureSourceView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    var onAttached: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { onAttached?() }
    }
}

struct LyricsPictureInPictureSource: UIViewRepresentable {
    let controller: LyricsPictureInPictureController

    func makeUIView(context: Context) -> LyricsPictureInPictureSourceView { controller.sourceView }
    func updateUIView(_ uiView: LyricsPictureInPictureSourceView, context: Context) {}
}
#endif
