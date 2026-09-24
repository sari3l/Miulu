import Foundation

@main struct LiveLyricsChecks {
    static func main() throws {
        let base = Date(timeIntervalSince1970: 1_000)
        let lyrics = LyricsDocument.parse(original: "[00:05.00]First\n[00:10.00]Second\n[01:00.00]Last",
                                          translated: "[00:05.00]第一句")
        func snapshot(_ time: Double, playing: Bool = true, preparing: Bool = false,
                      document: LyricsDocument? = lyrics, loading: Bool = false) -> LiveLyricsSnapshot {
            LiveLyricsSnapshot(trackID: "song", title: "Title", artist: "Artist", document: document,
                time: time, duration: 100, isPlaying: playing, isPreparing: preparing,
                isLoadingLyrics: loading, now: base)
        }
        precondition(snapshot(0).content.line == "前奏")
        precondition(snapshot(0).content.secondaryLine == "First")
        precondition(snapshot(5).content.line == "First")
        precondition(snapshot(5).content.secondaryLine == "第一句")
        precondition(snapshot(10).content.line == "Second")
        precondition(snapshot(10).staleDate == base.addingTimeInterval(52),
                     "A long instrumental gap must not become stale before the next lyric")
        precondition(snapshot(6).staleDate == base.addingTimeInterval(6))
        precondition(snapshot(8).staleDate == base.addingTimeInterval(4), "Seeking within a line changes its deadline")
        precondition(snapshot(6, playing: false).content.line == "First")
        precondition(snapshot(6, playing: false).staleDate == nil)
        precondition(snapshot(6, preparing: true).content.line == "正在准备播放…")
        precondition(snapshot(6, document: nil, loading: true).content.line == "正在获取歌词…")
        precondition(snapshot(6, document: nil).content.line == "暂无逐句歌词")
        precondition(snapshot(.nan).content.line == "前奏")
        precondition(snapshot(61).content.line == "Last")
        precondition(snapshot(6).content.line == "First", "Seeking backwards must select the earlier line")
        precondition(snapshot(6).needsPublication(after: nil))
        precondition(!snapshot(6).needsPublication(after: snapshot(6)), "Identical snapshots must not consume updates")
        precondition(!snapshot(6.2).needsPublication(after: snapshot(6)), "Ignore small clock jitter")
        precondition(snapshot(8).needsPublication(after: snapshot(6)), "A seek within the same lyric must refresh its deadline")
        precondition(snapshot(6, playing: false).needsPublication(after: snapshot(6)), "Pause must remove the running deadline")
        let unknownDuration = LiveLyricsSnapshot(trackID: "song", title: "Title", artist: "Artist",
            document: nil, time: 0, duration: 0, isPlaying: true, isPreparing: false,
            isLoadingLyrics: false, now: base)
        let knownDuration = LiveLyricsSnapshot(trackID: "song", title: "Title", artist: "Artist",
            document: nil, time: 0, duration: 240, isPlaying: true, isPreparing: false,
            isLoadingLyrics: false, now: base)
        precondition(knownDuration.content == unknownDuration.content)
        precondition(knownDuration.needsPublication(after: unknownDuration), "Learning duration must correct the fallback deadline")
        let coverName = String(repeating: "a", count: 64) + ".jpg"
        var withCover = snapshot(6)
        withCover.content.artworkFileName = coverName
        precondition(withCover.needsPublication(after: snapshot(6)), "A late cover must update even within the same lyric")
        precondition(!withCover.needsPublication(after: withCover), "An unchanged cover must not trigger extra publications")
        precondition(snapshot(6).needsPublication(after: withCover), "Removing a cover must clear the outgoing image")
        let legacyData = try JSONEncoder().encode(snapshot(6).content)
        let legacyContent = try JSONDecoder().decode(LiveLyricsContent.self, from: legacyData)
        precondition(legacyContent.artworkFileName == nil,
                     "Activities without a cover must remain decodable")
        for value in [String(repeating: "🇨🇳👨‍👩‍👧‍👦", count: 2000), String(repeating: "\\\"", count: 4000), String(repeating: "\u{01}", count: 4000)] {
            let content = LiveLyricsContent(trackID: value, title: value, artist: value,
                lineID: value, line: value, secondaryLine: value, isPlaying: true, isPreparing: false,
                artworkFileName: coverName)
            let encoded = try JSONEncoder().encode(content)
            precondition(encoded.count + 100 < 4096, "Content + attributes must fit ActivityKit payload limit")
            let decoded = try JSONDecoder().decode(LiveLyricsContent.self, from: encoded)
            precondition(decoded == content)
            precondition(!content.line.contains("�"), "Truncation must retain valid Unicode")
        }
        print("PASS: live lyrics line boundaries, intro, translation, seek, pause, buffering, missing lyrics, cover updates, stale dates and 4 KB Unicode payloads")
    }
}
