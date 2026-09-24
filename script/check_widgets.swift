import Foundation

@main
struct WidgetChecks {
    static func main() throws {
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            precondition(value(), message)
            count += 1
        }
        for page in ElkWidgetPage.allCases {
            let route = ElkWidgetRoute.open(page)
            check(ElkWidgetRoute(url: route.url) == route, "Navigation URL round trip: \(page)")
        }
        let identifier = "qq:playlist:中文 +/?&=%"
        let route = ElkWidgetRoute.play(itemID: identifier)
        check(ElkWidgetRoute(url: route.url) == route, "Opaque IDs survive URL escaping")
        check(ElkWidgetRoute(url: ElkWidgetRoute.open(.home).url) != route, "Open is never playback")
        let rejected = [
            "https://widget/play?item=x", "elk://other/play?item=x", "elk://widget/play",
            "elk://widget/play?item=", "elk://widget/play?item=a&item=b", "elk://widget/play?item=a&autoplay=true",
            "elk://widget/open?page=unknown", "elk://widget/open?page=home&item=x",
            "elk://widget/play?item=x#secret", "elk://user@widget/play?item=x",
            "elk://widget:123/play?item=x", "elk://widget/play?item=%0Ax"
        ]
        for value in rejected {
            check(ElkWidgetRoute(url: URL(string: value)!) == nil, "Reject malformed route: \(value)")
        }
        check(ElkWidgetRoute(url: ElkWidgetRoute.play(itemID: String(repeating: "a", count: 1_025)).url) == nil,
              "Reject oversized opaque IDs")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("elk-widget-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ElkWidgetSnapshotStore(directory: folder)
        check(store.read() == ElkWidgetSnapshot(), "No snapshot is an honest empty state")
        let item = ElkWidgetItem(id: "track:one", title: "One", subtitle: "Artist", playback: .tracks(Data("[]".utf8), localIDs: []))
        var snapshot = ElkWidgetSnapshot()
        snapshot.recent = [item]
        snapshot.recommendations = [ElkWidgetItem(id: "playlist:p", title: "Playlist", subtitle: "Curated",
            playback: .remotePlaylist(source: "netease", providerID: "123"))]
        snapshot.lyrics = ElkWidgetLyrics(track: item, lines: ["A remembered line"])
        snapshot.updatedAt = Date(timeIntervalSince1970: 123)
        try store.write(snapshot)
        check(store.read() == snapshot, "Snapshot and playback references persist atomically")
        check(snapshot.item(id: "track:one") == item, "Known item resolves")
        check(snapshot.item(id: "arbitrary-stream-url") == nil, "Unpublished IDs do not resolve")
        check(store.artworkURL(fileName: String(repeating: "a", count: 64) + ".jpg")?.deletingLastPathComponent().lastPathComponent == "Artwork",
              "Artwork resolves only below shared Artwork directory")
        for value in ["../snapshot.json", "/tmp/secret.jpg", String(repeating: "z", count: 64) + ".jpg", "cover.png"] {
            check(store.artworkURL(fileName: value) == nil, "Reject invalid/traversing image name")
        }
        try Data("broken JSON".utf8).write(to: folder.appendingPathComponent("snapshot.json"))
        check(store.read() == ElkWidgetSnapshot(), "Corrupt snapshot becomes empty")
        snapshot.version = 999
        try store.write(snapshot)
        check(store.read() == ElkWidgetSnapshot(), "Unsupported schema becomes empty")
        check(ElkWidgetSnapshotStore(directory: nil).read() == ElkWidgetSnapshot(), "Missing entitlement is empty")

        check(ElkWidgetLyricExcerpt.lines(["", "作词：A", "作曲: B", "//", "First", "First", "Second", "Third", "Fourth"], plainText: nil)
            == ["First", "Second", "Third"], "Excerpt skips credits and consecutive duplicates, caps at three")
        check(ElkWidgetLyricExcerpt.lines([], plainText: "First\n\nSecond") == ["First", "Second"], "Untimed lyrics work")
        check(ElkWidgetLyricExcerpt.lines([], plainText: nil).isEmpty, "Missing lyrics remain missing")
        check(ElkWidgetLyricExcerpt.lines([String(repeating: "字", count: 300)], plainText: nil).first?.count == 120,
              "Very long lyric lines are bounded")
        let excerpt = ["晚风停在窗边", "把今天轻轻收藏"]
        check(ElkWidgetLyricExcerpt.lines(["简单爱 - 周杰伦 (Jay Chou)", "词：作者", "曲：作者"] + excerpt,
              plainText: nil, trackTitle: "简单爱", artistName: "周杰伦") == excerpt,
              "Provider title/artist header and credits are excluded before the excerpt")
        check(ElkWidgetLyricExcerpt.lines(["簡單愛　－　周杰倫（Jay Chou）", "作詞：作者"] + excerpt,
              plainText: nil, trackTitle: "简单爱", artistName: "周杰伦") == excerpt,
              "Header recognition supports traditional Chinese and full-width punctuation")
        check(ElkWidgetLyricExcerpt.lines([], plainText: (["简单爱 — 周杰伦", "编曲：作者"] + excerpt).joined(separator: "\n"),
              trackTitle: "简单爱", artistName: "周杰伦") == excerpt,
              "Untimed lyrics use the same title-aware header filtering")
        check(ElkWidgetLyricExcerpt.lines(["简单爱", "作曲：作者"] + excerpt,
              plainText: nil, trackTitle: "简单爱", artistName: "周杰伦") == excerpt,
              "Standalone title directly before credits is metadata")
        check(ElkWidgetLyricExcerpt.lines(["简单爱"] + excerpt, plainText: nil,
              trackTitle: "简单爱", artistName: "周杰伦") == ["简单爱"] + excerpt,
              "A first lyric equal to the title is preserved without metadata evidence")
        check(ElkWidgetLyricExcerpt.lines(["晚风停在窗边", "简单爱 - 周杰伦", "把今天轻轻收藏"],
              plainText: nil, trackTitle: "简单爱", artistName: "周杰伦").count == 3,
              "Header filtering never removes text after the lyric body starts")
        check(ElkWidgetLyricExcerpt.lines(["Simple - Artist Extra", "A lyric"], plainText: nil,
              trackTitle: "Simple", artistName: "Artist").first == "Simple - Artist Extra",
              "An artist name must match a whole credit rather than an arbitrary prefix")
        check(ElkWidgetLyricExcerpt.lines(["In - Between - Artist (Alias)", "A lyric"], plainText: nil,
              trackTitle: "In - Between", artistName: "Artist") == ["A lyric"],
              "Hyphens inside song titles are not mistaken for the artist separator")
        let qqCoverHeader = "永远在身边 (《留在我身边》中文版翻唱) - 大嘴巴 (Da mouth)"
        check(ElkWidgetLyricExcerpt.lines([qqCoverHeader, "第一句正文", "第二句正文"], plainText: nil,
              trackTitle: "永远在身边", artistName: "大嘴巴") == ["第一句正文", "第二句正文"],
              "QQ's title description and artist alias are recognized as one complete header")
        check(ElkWidgetLyricExcerpt.lines(["永远在身边（《留在我身边》中文版翻唱）－ 大嘴巴（Da mouth）", "第一句正文"],
              plainText: nil, trackTitle: "永远在身边", artistName: "大嘴巴") == ["第一句正文"],
              "Parenthetical QQ headers support full-width punctuation")
        let titlePrefixLyrics = [
            "永远在身边 (每个清晨) 仍是我心愿",
            "永远在身边 (Live) - 大嘴巴以外的人",
            "永远在身边 (Live) - 大嘴巴 (Da mouth) 再唱一句",
            "永远在身边 (Live - 大嘴巴",
            "永远在身边 (Live) (录音室) - 大嘴巴",
            "永远在身边的约定 - 大嘴巴"
        ]
        for value in titlePrefixLyrics {
            check(ElkWidgetLyricExcerpt.lines([value, "下一句正文"], plainText: nil,
                  trackTitle: "永远在身边", artistName: "大嘴巴").first == value,
                  "Only a complete metadata header is excluded: \(value)")
        }
        check(ElkWidgetLyricExcerpt.lines(["第一句正文", qqCoverHeader, "第二句正文"], plainText: nil,
              trackTitle: "永远在身边", artistName: "大嘴巴")[1] == qqCoverHeader,
              "Version-description header filtering stays restricted to the pre-lyric prefix")
        let qqCoverDocument = LyricsDocument.parse(original: "[00:00]\(qqCoverHeader)\n[00:05]第一句正文\n[00:10]第二句正文")
        let qqCoverIntro = ElkWidgetLyricPlayback.frame(document: qqCoverDocument, time: 0,
            isPlaying: true, isPreparing: false, isLoading: false, trackTitle: "永远在身边", artistName: "大嘴巴")
        check(qqCoverIntro.current == "前奏" && qqCoverIntro.next == "第一句正文",
              "QQ cover regression: the intro previews a real lyric rather than the title header")

        let legacyJSON = """
        {"version":1,"updatedAt":0,"recent":[],"recommendations":[],"lyrics":{
          "track":{"id":"legacy","title":"Old song","subtitle":"Artist",
                   "playback":{"remotePlaylist":{"source":"netease","providerID":"123"}}},
          "lines":["Old excerpt","Second line"]}}
        """
        let legacy = try JSONDecoder().decode(ElkWidgetSnapshot.self, from: Data(legacyJSON.utf8))
        check(legacy.lyrics?.frame == nil && legacy.lyrics?.lines == ["Old excerpt", "Second line"],
              "Version 1 JSON without frame decodes without losing its legacy excerpt")
        let nullableJSON = legacyJSON.replacingOccurrences(of: "\"lines\":[", with: "\"frame\":null,\"lines\":[")
        let nullable = try JSONDecoder().decode(ElkWidgetSnapshot.self, from: Data(nullableJSON.utf8))
        check(nullable.lyrics?.frame == nil, "An explicitly null frame is backwards compatible")

        let timed = LyricsDocument.parse(original: """
        [00:00.00]Simple - Artist (Alias)
        [00:00.50]词：作者
        [00:01.00]曲：作者
        [00:05.00]First line
        [00:10.00]Second line
        [00:15.00]Last line
        """)
        func frame(_ time: TimeInterval, document: LyricsDocument? = timed,
                   playing: Bool = true, preparing: Bool = false, loading: Bool = false) -> ElkWidgetLyricsFrame {
            ElkWidgetLyricPlayback.frame(document: document, time: time, isPlaying: playing,
                isPreparing: preparing, isLoading: loading, trackTitle: "Simple", artistName: "Artist")
        }
        check(frame(0).current == "前奏" && frame(0).next == "First line", "Title and credits never become the current lyric")
        check(frame(2).lineID == "status:intro", "Intro identity remains stable across metadata timestamps")
        check(frame(4.999).current == "前奏", "A future lyric is not shown early")
        check(frame(5).current == "First line" && frame(5).next == "Second line", "Boundary selects current and next lines")
        check(frame(5).lineID == timed.lines[3].id, "Filtering preserves the original timestamp identity")
        check(frame(9.999).lineID == frame(5).lineID, "Time progressing within a line does not generate a new identity")
        check(frame(10).current == frame(5).next, "Previewed next line becomes current at its timestamp")
        check(frame(0).nextLineID == frame(5).lineID && frame(5).nextLineID == frame(10).lineID,
              "The preview retains its identity when promoted, including intro-to-first-line")
        check(frame(15).nextLineID == nil, "The final lyric has no phantom preview identity")
        check(frame(15).current == "Last line" && frame(15).next.isEmpty, "Final line has no invented next lyric")
        check(frame(1_000).lineID == frame(15).lineID, "After the last timestamp the final line stays stable")
        check(frame(10).current == "Second line" && frame(5).current == "First line", "Backward seeking reselects the earlier line")
        let paused = frame(7, playing: false)
        check(paused.current == frame(7).current && paused.next == frame(7).next && paused.lineID == frame(7).lineID,
              "Pause retains both displayed lyrics and their identity")
        check(!paused.isPlaying && !paused.isPreparing, "Pause flags remain explicit")
        check(paused.nextLineID == frame(7).nextLineID, "Pause preserves the preview's identity")
        let preparing = frame(7, preparing: true)
        check(preparing.lineID == "status:preparing" && preparing.current == "正在准备播放…" && preparing.next.isEmpty,
              "Buffering has a stable honest placeholder, not advancing lyrics")
        check(preparing.isPlaying && preparing.isPreparing, "Buffering retains playback intent")
        check(frame(7).current == "First line", "Resuming from buffering restores the selected lyric")
        check(frame(0, document: nil, loading: true).lineID == "status:loading", "A pending document is distinguished from unavailable lyrics")
        check(frame(0, document: nil).current == "暂无歌词", "A missing document is an honest empty state")
        check(frame(7, loading: true).current == "First line", "Valid cached lyrics remain visible during a refresh")
        let empty = LyricsDocument(lines: [])
        check(frame(0, document: empty).lineID == "status:unavailable", "Empty documents produce the unavailable state")
        check(frame(0, document: empty, loading: true).lineID == "status:loading", "Empty documents being loaded do not prematurely claim failure")
        let metadataOnly = LyricsDocument.parse(original: "[00:00]Simple - Artist\n[00:01]编曲：作者\n[00:02]//")
        check(frame(10, document: metadataOnly).lineID == "status:unavailable", "A metadata-only LRC is not treated as lyrics")
        let untimed = LyricsDocument(lines: [], plainText: "Simple - Artist\n作词：作者\nOne\nTwo\nThree")
        check(frame(0, document: untimed).current == "One" && frame(0, document: untimed).next == "Two",
              "Untimed documents expose two real lines after filtering metadata")
        check(frame(0, document: untimed) == frame(90, document: untimed), "Untimed lyrics do not pretend to follow a fabricated clock")
        let untimedRepeat = LyricsDocument(lines: [], plainText: "One\nOne\nTwo")
        check(frame(0, document: untimedRepeat).next == "One", "Untimed playback pairs retain repeated real lines")
        let untimedSingle = LyricsDocument(lines: [], plainText: "Only line")
        check(frame(0, document: untimedSingle).current == "Only line" && frame(0, document: untimedSingle).next.isEmpty,
              "A one-line document has no fabricated second line")
        let duplicateTimes = LyricsDocument.parse(original: "[00:05]First version\n[00:05]Selected version\n[00:10]Next first\n[00:10]Next selected")
        check(frame(5, document: duplicateTimes).lineID == duplicateTimes.currentLine(at: 5)?.id,
              "Repeated timestamps select the last usable occurrence, matching LyricsDocument")
        check(frame(0, document: duplicateTimes).next == "Selected version", "Intro previews the actual first selected occurrence")
        check(frame(5, document: duplicateTimes).next == "Next selected", "Next preview resolves equal-time groups consistently")
        check(frame(5, document: duplicateTimes).nextLineID == frame(10, document: duplicateTimes).lineID,
              "Equal-time collapse preserves the same preview and promoted identity")
        let repeatedText = LyricsDocument.parse(original: "[00:05]Same chorus\n[00:10]Same chorus\n[00:15]Outro")
        check(frame(5, document: repeatedText).current == frame(10, document: repeatedText).current
              && frame(5, document: repeatedText).lineID != frame(10, document: repeatedText).lineID,
              "Repeated chorus text keeps distinct timestamp identities for upward transitions")
        check(frame(5, document: repeatedText).nextLineID == frame(10, document: repeatedText).lineID
              && frame(5, document: repeatedText).lineID != frame(5, document: repeatedText).nextLineID,
              "Identical consecutive lyric text never creates duplicate row identities")
        let blankLines = LyricsDocument.parse(original: "[00:05]One\n[00:10]//\n[00:15]Two")
        check(frame(5, document: blankLines).next == "Two", "Blank or placeholder lyric lines are not displayed as the second lyric")
        check(frame(5, document: blankLines).nextLineID == frame(15, document: blankLines).lineID,
              "Filtered lines do not break promotion identity")
        for role in ["男", "女", "合", "合唱"] {
            for colon in [":", "："] {
                let roleDocument = LyricsDocument.parse(original: "[00:00]\(role)\(colon)\n[00:05]One\n[00:10]\(role)\(colon)\n[00:15]Two")
                check(frame(0, document: roleDocument).next == "One"
                      && frame(5, document: roleDocument).next == "Two"
                      && frame(10, document: roleDocument).current == "One",
                      "Standalone role \(role)\(colon) never occupies current or next lyric")
            }
        }
        let spacedRoles = LyricsDocument.parse(original: "[00:00] 女 ： \n[00:05]One\n[00:10] 合唱 : \n[00:15]Two")
        check(frame(5, document: spacedRoles).next == "Two", "Surrounding whitespace does not turn a role marker into a lyric")
        check(frame(15, document: spacedRoles).lineID == spacedRoles.lines[3].id,
              "Removing role markers preserves actual lyric timestamp identities")
        let roleAtSameTime = LyricsDocument.parse(original: "[00:05]One\n[00:05]女：\n[00:10]男：Two")
        check(frame(5, document: roleAtSameTime).current == "One"
              && frame(5, document: roleAtSameTime).next == "男：Two",
              "A role label at the same timestamp cannot replace a real lyric")
        let rolePrefixedLyrics = ["男：实际歌词", "女: 实际歌词", "合：实际歌词：", "合唱: 实际歌词", "合唱团：", "男", "女"]
        check(ElkWidgetLyricExcerpt.contentIndices(in: rolePrefixedLyrics) == Array(rolePrefixedLyrics.indices),
              "Role-prefixed lyrics, longer role names and ordinary words are never removed")
        let untimedRoles = LyricsDocument(lines: [], plainText: "女：\nOne\n男:\nTwo")
        check(frame(0, document: untimedRoles).current == "One" && frame(0, document: untimedRoles).next == "Two",
              "Untimed lyric pairs use the same exact role-marker filter")
        check(ElkWidgetLyricExcerpt.lines(["男：", "One", "合唱:", "Two"], plainText: nil) == ["One", "Two"],
              "Legacy excerpts also omit standalone role labels")
        check(frame(-1).lineID == "status:intro", "Negative seek time is clamped safely")
        check(frame(.nan).lineID == "status:intro" && frame(.infinity).lineID == "status:intro",
              "Non-finite playback times are sanitized")
        check(frame(.greatestFiniteMagnitude).current == "Last line", "Huge finite times do not overflow integer conversion")
        let sameTitle = LyricsDocument.parse(original: "[00:00]Simple\n[00:05]Actual next lyric")
        check(frame(0, document: sameTitle).current == "Simple", "A title-matching actual first lyric is preserved without credit evidence")
        let titleWithCredits = LyricsDocument.parse(original: "[00:00]Simple\n[00:01]作词：作者\n[00:05]Actual lyric")
        check(frame(0, document: titleWithCredits).next == "Actual lyric", "A standalone metadata title before credits is filtered")
        let hostileText = String(repeating: "🇨🇳👨‍👩‍👧‍👦", count: 1_000)
        let boundedFrame = ElkWidgetLyricsFrame(lineID: String(repeating: "x", count: 1_000),
            nextLineID: String(repeating: "y", count: 1_000),
            current: hostileText, next: "Line\nwith\twhitespace\u{01}", isPlaying: false, isPreparing: false)
        check(boundedFrame.current.utf8.count <= 480 && boundedFrame.lineID.utf8.count <= 96,
              "Frame text and identity are bounded in bytes, including complex emoji")
        check(!boundedFrame.current.contains("�") && boundedFrame.next == "Line with whitespace",
              "Bounding preserves valid Unicode and collapses embedded line breaks")
        check(boundedFrame.nextLineID?.utf8.count == 96, "Preview identities have the same byte bound as current identities")
        let oldFrameJSON = """
        {"lineID":"old:0","current":"One","next":"Two","isPlaying":true,"isPreparing":false}
        """
        let oldFrame = try JSONDecoder().decode(ElkWidgetLyricsFrame.self, from: Data(oldFrameJSON.utf8))
        check(oldFrame.nextLineID == nil && oldFrame.next == "Two", "Previously persisted frames without preview identity still decode")
        check(ElkWidgetLyricMotion.minimumReloadInterval > ElkWidgetLyricMotion.scrollDuration + ElkWidgetLyricMotion.revealDuration,
              "Reload request spacing leaves time for both motion phases")
        snapshot.version = ElkWidgetSnapshot.currentVersion
        snapshot.lyrics = ElkWidgetLyrics(track: item, lines: excerpt, frame: frame(5))
        try store.write(snapshot)
        check(store.read().lyrics?.frame == frame(5) && store.read().lyrics?.lines == excerpt,
              "A playback frame round trips alongside the legacy fallback excerpt")
        print("Passed \(count) widget snapshot, explicit-play route, lyric excerpt and playback-frame checks")
    }
}
