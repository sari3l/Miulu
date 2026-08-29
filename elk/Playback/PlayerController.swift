import AVFoundation
import Foundation
import Observation
import SwiftData

enum RepeatMode: String, CaseIterable {
    case off
    case all
    case one
}

enum PlayerInspector: Equatable {
    case lyrics
    case queue
}

enum MacChrome: Equatable {
    case library
    case nowPlaying
}

@Observable
final class PlayerController {
    var currentTrack: Track?
    var queue: [Track] = []
    var queueIndex: Int = 0
    var isPlaying = false
    var currentTime: TimeInterval = 0
    var isShuffled = false
    var repeatMode: RepeatMode = .off
    var showNowPlaying = false
    var macChrome: MacChrome = .library
    var volume: Double = 0.8 {
        didSet { engine.volume = Float(volume) }
    }
    var isInspectorPresented = false
    var inspector: PlayerInspector = .lyrics
    var nowPlayingPanel: PlayerInspector? = nil
    var isResolving = false
    var unblockSource: String?
    var playbackError: String?

    private let engine = AVPlayer()
    var routePlayer: AVPlayer { engine }
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var resolveTask: Task<Void, Never>?
    private var resolveGeneration = 0
    private var itemDuration: TimeInterval = 0

    init() {
        engine.actionAtItemEnd = .pause
        engine.volume = Float(volume)
        timeObserver = engine.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let seconds = time.seconds
                if seconds.isFinite {
                    self.currentTime = seconds
                }
                let itemSeconds = self.engine.currentItem?.duration.seconds ?? 0
                if itemSeconds.isFinite, itemSeconds > 0 {
                    self.itemDuration = itemSeconds
                }
            }
        }
#if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {}
#endif
    }

    func presentNowPlaying() {
        showNowPlaying = true
        macChrome = .nowPlaying
    }

    func dismissNowPlaying() {
        showNowPlaying = false
        macChrome = .library
    }

    var upcoming: [Track] {
        let next = queueIndex + 1
        guard next < queue.count else { return [] }
        return Array(queue[next...])
    }

    func toggleLyrics() {
        if inspector == .lyrics, isInspectorPresented {
            isInspectorPresented = false
        } else {
            inspector = .lyrics
            isInspectorPresented = true
        }
    }

    func toggleQueue() {
        if inspector == .queue, isInspectorPresented {
            isInspectorPresented = false
        } else {
            inspector = .queue
            isInspectorPresented = true
        }
    }

    func toggleNowPlayingLyrics() {
        nowPlayingPanel = nowPlayingPanel == .lyrics ? nil : .lyrics
    }

    func toggleNowPlayingQueue() {
        nowPlayingPanel = nowPlayingPanel == .queue ? nil : .queue
    }

    func clearUpcoming() {
        guard queue.indices.contains(queueIndex) else {
            queue = []
            queueIndex = 0
            return
        }
        queue = Array(queue.prefix(queueIndex + 1))
    }

    var duration: TimeInterval {
        if itemDuration > 0 { return itemDuration }
        return currentTrack?.duration ?? 0
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    var sourceCaption: String {
        if isResolving { return "正在解锁音源…" }
        if let playbackError { return playbackError }
        if let unblockSource { return "音源 · \(unblockSource)" }
        return ""
    }

    func play(_ track: Track, in queue: [Track] = [], context: ModelContext) {
        let resolved = queue.isEmpty ? [track] : queue
        currentTrack = track
        self.queue = resolved
        queueIndex = resolved.firstIndex(where: { $0.sourceKey == track.sourceKey }) ?? 0
        context.insert(PlayEvent(playedAt: .now, track: track))
        startPlayback()
    }

    func toggle() {
        guard currentTrack != nil else { return }
        if isPlaying {
            engine.pause()
            isPlaying = false
        } else if engine.currentItem == nil {
            startPlayback()
        } else {
            engine.play()
            isPlaying = true
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        switch repeatMode {
        case .one:
            seek(0)
            engine.play()
            isPlaying = true
        case .all, .off:
            let nextIndex = queueIndex + 1
            if nextIndex < queue.count {
                queueIndex = nextIndex
                currentTrack = queue[nextIndex]
                startPlayback()
            } else if repeatMode == .all {
                queueIndex = 0
                currentTrack = queue[0]
                startPlayback()
            } else {
                isPlaying = false
                currentTime = duration
                engine.pause()
            }
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime > 3 {
            seek(0)
            return
        }
        let prev = queueIndex - 1
        if prev >= 0 {
            queueIndex = prev
            currentTrack = queue[prev]
            startPlayback()
        } else {
            seek(0)
        }
    }

    func seek(_ time: TimeInterval) {
        let clamped = min(max(time, 0), duration)
        currentTime = clamped
        engine.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    func restore(from context: ModelContext) {
        guard currentTrack == nil else { return }
        var descriptor = FetchDescriptor<PlayEvent>(
            sortBy: [SortDescriptor(\.playedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        guard let event = try? context.fetch(descriptor).first, let track = event.track else { return }
        currentTrack = track
        queue = [track]
        queueIndex = 0
        currentTime = 0
        isPlaying = false
    }

    private func startPlayback() {
        guard let track = currentTrack else { return }
        resolveTask?.cancel()
        resolveGeneration += 1
        let generation = resolveGeneration
        currentTime = 0
        itemDuration = track.duration
        isPlaying = true
        isResolving = true
        unblockSource = nil
        playbackError = nil
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        detachEndObserver()

        let query = UnblockQuery(track)
        let cachedURL = track.streamURL.flatMap(URL.init(string:))
        resolveTask = Task {
            await resolveAndLoad(query, cachedURL: cachedURL, generation: generation)
        }
    }

    private func resolveAndLoad(_ query: UnblockQuery, cachedURL: URL?, generation: Int) async {
        var url = cachedURL
        var source: String?

        if url == nil, let unblocked = await UnblockService.resolve(query) {
            url = unblocked.url
            source = unblocked.source
        }

        guard !Task.isCancelled, generation == resolveGeneration else { return }
        isResolving = false
        unblockSource = source

        guard let url else {
            playbackError = "无法解锁音源"
            isPlaying = false
            return
        }

        let shouldPlay = isPlaying
        attach(url)
        if shouldPlay {
            engine.play()
            isPlaying = true
        }
    }

    private func attach(_ url: URL) {
        let item = AVPlayerItem(url: url)
        detachEndObserver()
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.next()
            }
        }
        engine.replaceCurrentItem(with: item)
        engine.volume = Float(volume)
    }

    private func detachEndObserver() {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }
}
