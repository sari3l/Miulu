import Foundation

/// Pure selection only. The caller owns publication cadence and WidgetKit
/// refreshes; no clock, timer, persistence or playback side effect lives here.
nonisolated enum ElkWidgetLyricPlayback {
    static func frame(document: LyricsDocument?, time: TimeInterval,
                      isPlaying: Bool, isPreparing: Bool, isLoading: Bool,
                      trackTitle: String, artistName: String) -> ElkWidgetLyricsFrame {
        func result(_ id: String, _ current: String, _ next: String = "", nextID: String? = nil) -> ElkWidgetLyricsFrame {
            ElkWidgetLyricsFrame(lineID: id, nextLineID: nextID, current: current, next: next,
                                 isPlaying: isPlaying, isPreparing: isPreparing)
        }

        if isPreparing { return result("status:preparing", "正在准备播放…") }
        guard let document else {
            return isLoading ? result("status:loading", "正在获取歌词…") : result("status:unavailable", "暂无歌词")
        }

        if document.lines.isEmpty {
            let rawLines = document.plainText?.components(separatedBy: .newlines) ?? []
            let indices = ElkWidgetLyricExcerpt.contentIndices(in: rawLines,
                trackTitle: trackTitle, artistName: artistName)
            let lines = indices.prefix(2).map { rawLines[$0] }
            if let first = lines.first {
                // No timestamps means no defensible time-based advancement.
                // Retain two actual lines without inventing a scrolling clock.
                return result("plain:0", first, lines.dropFirst().first ?? "", nextID: lines.count > 1 ? "plain:1" : nil)
            }
            return isLoading ? result("status:loading", "正在获取歌词…") : result("status:unavailable", "暂无歌词")
        }

        let indices = ElkWidgetLyricExcerpt.contentIndices(in: document.lines.map(\.text),
            trackTitle: trackTitle, artistName: artistName)
        guard !indices.isEmpty else {
            return isLoading ? result("status:loading", "正在获取歌词…") : result("status:unavailable", "暂无歌词")
        }
        // LyricsDocument already sorts by time and preserves occurrence order.
        // Collapsing each equal-time group to its last usable occurrence follows
        // currentLine(at:), and ensures previewed next == next frame's current.
        var lines: [LyricsLine] = []
        for index in indices {
            let line = document.lines[index]
            if lines.last?.startTimeMilliseconds == line.startTimeMilliseconds {
                lines[lines.count - 1] = line
            } else { lines.append(line) }
        }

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
