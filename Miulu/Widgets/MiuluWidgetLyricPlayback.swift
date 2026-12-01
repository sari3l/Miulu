import Foundation

/// Pure selection, also used by the extension's compatibility checks.
nonisolated enum MiuluWidgetLyricPlayback {
    enum Timeline: Sendable {
        case unavailable
        case plain([String])
        case timed([LyricsLine])
    }

    static func prepare(document: LyricsDocument?, trackTitle: String, artistName: String) -> Timeline {
        guard let document else { return .unavailable }
        if document.lines.isEmpty {
            let raw = document.plainText?.components(separatedBy: .newlines) ?? []
            let indices = MiuluWidgetLyricExcerpt.contentIndices(in: raw, trackTitle: trackTitle, artistName: artistName)
            let lines = indices.prefix(2).map { raw[$0] }
            return lines.isEmpty ? .unavailable : .plain(lines)
        }
        let indices = MiuluWidgetLyricExcerpt.contentIndices(in: document.lines.map(\.text),
            trackTitle: trackTitle, artistName: artistName)
        var lines: [LyricsLine] = []
        for index in indices {
            let line = document.lines[index]
            if lines.last?.startTimeMilliseconds == line.startTimeMilliseconds {
                lines[lines.count - 1] = line
            } else { lines.append(line) }
        }
        return lines.isEmpty ? .unavailable : .timed(lines)
    }

    static func frame(document: LyricsDocument?, time: TimeInterval,
                      isPlaying: Bool, isPreparing: Bool, isLoading: Bool,
                      trackTitle: String, artistName: String) -> MiuluWidgetLyricsFrame {
        frame(timeline: isPreparing ? .unavailable : prepare(document: document, trackTitle: trackTitle, artistName: artistName),
              time: time, isPlaying: isPlaying, isPreparing: isPreparing, isLoading: isLoading)
    }

    static func frame(timeline: Timeline, time: TimeInterval, isPlaying: Bool,
                      isPreparing: Bool, isLoading: Bool) -> MiuluWidgetLyricsFrame {
        func result(_ id: String, _ current: String, _ next: String = "", nextID: String? = nil) -> MiuluWidgetLyricsFrame {
            MiuluWidgetLyricsFrame(lineID: id, nextLineID: nextID, current: current, next: next,
                                 isPlaying: isPlaying, isPreparing: isPreparing)
        }
        if isPreparing { return result("status:preparing", "正在准备播放…") }
        switch timeline {
        case .unavailable:
            return isLoading ? result("status:loading", "正在获取歌词…") : result("status:unavailable", "暂无歌词")
        case .plain(let lines):
            return result("plain:0", lines[0], lines.dropFirst().first ?? "", nextID: lines.count > 1 ? "plain:1" : nil)
        case .timed(let lines):
            let time = time.isFinite ? max(0, time) : 0
            var lower = 0
            var upper = lines.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if lines[middle].startTime <= time { lower = middle + 1 }
                else { upper = middle }
            }
            guard lower > 0 else { return result("status:intro", "前奏", lines[0].text, nextID: lines[0].id) }
            let current = lines[lower - 1]
            let next = lower < lines.count ? lines[lower] : nil
            return result(current.id, current.text, next?.text ?? "", nextID: next?.id)
        }
    }
}

nonisolated struct MiuluWidgetLyricRequest: Sendable {
    let track: MiuluWidgetItem
    let artworkReference: String?
    let documentRevision: UInt64
    let document: LyricsDocument?
    let trackTitle: String
    let artistName: String
    let time: TimeInterval
    let isPlaying: Bool
    let isPreparing: Bool
    let isLoading: Bool
}

/// Filtering a whole lyric document runs once per assigned document, off the
/// UI actor. Boundaries and seeks then use the cached timeline's binary search.
actor MiuluWidgetLyricRenderer {
    private struct Key: Equatable {
        let trackID: String
        let revision: UInt64
        let title: String
        let artist: String
    }
    private let prepare: @Sendable (LyricsDocument?, String, String) -> MiuluWidgetLyricPlayback.Timeline
    private var key: Key?
    private var timeline: MiuluWidgetLyricPlayback.Timeline = .unavailable
    private(set) var preparationCount = 0

    init(prepare: @escaping @Sendable (LyricsDocument?, String, String) -> MiuluWidgetLyricPlayback.Timeline = {
        MiuluWidgetLyricPlayback.prepare(document: $0, trackTitle: $1, artistName: $2)
    }) { self.prepare = prepare }

    func frame(_ request: MiuluWidgetLyricRequest) -> MiuluWidgetLyricsFrame {
        if !request.isPreparing {
            let key = Key(trackID: request.track.id, revision: request.documentRevision,
                          title: request.trackTitle, artist: request.artistName)
            if self.key != key {
                timeline = prepare(request.document, request.trackTitle, request.artistName)
                self.key = key
                preparationCount += 1
            }
        }
        return MiuluWidgetLyricPlayback.frame(timeline: timeline, time: request.time,
            isPlaying: request.isPlaying, isPreparing: request.isPreparing, isLoading: request.isLoading)
    }
}

/// One in-flight render and one replaceable newest request. A seek, track change
/// or stop invalidates old results without enqueuing every intermediate frame.
@MainActor
final class MiuluWidgetLyricPublication {
    private let renderer: MiuluWidgetLyricRenderer
    private var task: Task<Void, Never>?
    private var pending: MiuluWidgetLyricRequest?
    private var revision: UInt64 = 0
    var onFrame: ((MiuluWidgetLyricRequest, MiuluWidgetLyricsFrame) -> Void)?

    init(renderer: MiuluWidgetLyricRenderer = MiuluWidgetLyricRenderer()) { self.renderer = renderer }

    func submit(_ request: MiuluWidgetLyricRequest) {
        revision &+= 1
        pending = request
        guard task == nil else { return }
        task = Task { [weak self] in
            guard let self else { return }
            while let request = self.pending {
                let revision = self.revision
                self.pending = nil
                let frame = await self.renderer.frame(request)
                guard self.revision == revision else { continue }
                self.onFrame?(request, frame)
            }
            self.task = nil
        }
    }

    func stop() {
        revision &+= 1
        pending = nil
    }

    func flush() async { while let task { await task.value } }
}
