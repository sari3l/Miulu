import Foundation

nonisolated struct LiveLyricsSnapshot: Equatable, Sendable {
    var content: LiveLyricsContent
    let staleDate: Date?

    func needsPublication(after previous: Self?) -> Bool {
        guard let previous, previous.content == content else { return true }
        switch (previous.staleDate, staleDate) {
        case (.some(let old), .some(let new)): return abs(old.timeIntervalSince(new)) > 0.5
        case (.none, .none): return false
        default: return true
        }
    }

    init(trackID: String, title: String, artist: String, document: LyricsDocument?,
         time: TimeInterval, duration: TimeInterval, isPlaying: Bool,
         isPreparing: Bool, isLoadingLyrics: Bool, now: Date = .now) {
        let time = time.isFinite ? max(0, time) : 0
        let current = document?.currentLine(at: time)
        let next = document?.lines.first { $0.startTime > time }
        let line: String
        let secondary: String
        if isPreparing {
            line = "正在准备播放…"
            secondary = ""
        } else if let current {
            line = current.text
            secondary = current.translation ?? next?.text ?? ""
        } else if isLoadingLyrics {
            line = "正在获取歌词…"
            secondary = ""
        } else if let next {
            line = "前奏"
            secondary = next.text
        } else {
            line = "暂无逐句歌词"
            secondary = ""
        }
        content = LiveLyricsContent(trackID: trackID, title: title, artist: artist,
            lineID: current?.id ?? "", line: line, secondaryLine: secondary,
            isPlaying: isPlaying, isPreparing: isPreparing)
        if isPlaying {
            // The next line's deadline also hides stale lyrics if the app is
            // killed or suspended. Paused lyrics stay fixed without a timer.
            let untilNext = next.map { $0.startTime - time }
            let untilEnd = duration.isFinite && duration > time ? duration - time : nil
            staleDate = now.addingTimeInterval(max(2, untilNext ?? untilEnd ?? 15) + 2)
        } else {
            staleDate = nil
        }
    }
}
