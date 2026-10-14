import Foundation

@main struct LyricsSharingProbe {
    static func main() {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            precondition(condition(), name); count += 1; print("PASS \(name)")
        }
        let lines = (0..<8).map { LyricsShareLine(id: "\($0)", text: String(repeating: "春", count: 20)) }
        var selection = LyricsShareSelection(lines: lines, initialLineID: "2")
        check(selection.range == 2...2 && selection.characterCount == 20, "current line is initial anchor")
        selection.tap("2")
        check(selection.range == nil && !selection.canShare, "tap single selection clears")
        selection.tap("4"); selection.tap("2")
        check(selection.range == 2...4 && selection.characterCount == 60, "reverse selection forms inclusive range")
        selection.tap("3")
        check(selection.range == 3...3, "inside range starts a new anchor")
        selection.tap("5"); selection.tap("1")
        check(selection.range == 1...5, "expand continuous range in both directions")
        selection.tap("6")
        check(selection.range == 1...6 && selection.characterCount == 120, "valid expansion remains shareable")
        selection.tap("0")
        check(selection.range == 0...6 && selection.characterCount == 140, "newlines do not count")
        check(selection.tap("7") == .needsReplacement, "oversized range asks before replacement")
        check(selection.range == 0...6 && selection.pendingReplacement == 7, "over-limit tap preserves selection")
        selection.cancelReplacement()
        check(selection.range == 0...6 && selection.pendingReplacement == nil, "cancel preserves selection")
        selection.tap("7"); selection.replace()
        check(selection.range == 7...7 && selection.characterCount == 20, "replace starts from tapped line")
        let oversized = LyricsShareLine(id: "long", text: String(repeating: "文", count: 150))
        var large = LyricsShareSelection(lines: [lines[0], oversized], initialLineID: "0")
        check(large.tap("long") == .lineTooLong && large.range == 0...0, "single oversized line cannot replace")
        check(LyricsShareText.isValid(String(repeating: "文", count: 149)), "149 visible characters accepted")
        check(!LyricsShareText.isValid(String(repeating: "文", count: 150)), "150 visible characters rejected")
        check(LyricsShareText.characterCount("👩🏽‍🚀 e\u{301}，\n雨") == 5, "graphemes, spaces and punctuation counted; newline excluded")
        check(!LyricsShareText.isValid(" \n ") && !LyricsShareText.isValid("bad\u{0}"), "empty and control characters rejected")
        let document = LyricsDocument.parse(original: "[00:01]第一行\n[00:02]第二行\n[00:02]第二行", translated: "[00:01]Translation")
        check(document.shareLines.count == 3 && Set(document.shareLines.map(\.id)).count == 3, "duplicate timed lines retain unique IDs")
        check(document.shareLines[0].text == "第一行", "share only original lyrics")
        let plain = LyricsDocument.parse(original: "第一行\n\n第二行")
        check(plain.shareLines.map(\.text) == ["第一行", "第二行"], "plain text lyrics supported")
        check(LyricsDocument.parse(original: "").shareLines.isEmpty, "no entry for empty lyrics")
        let link = MusicContentLink(kind: .lyrics, source: "qq", identifier: "mid", excerpt: "听见风\n看见光")
        check(MusicContentLink(url: link.url) == link && MusicContentLink(url: link.appURL) == link, "lyric links preserve range text")
        check(link.playsOnOpen && !MusicContentLink(kind: .track, source: "qq", identifier: "mid").playsOnOpen, "only lyric links autoplay")
        check(MusicContentLink(url: MusicContentLink(kind: .lyrics, source: "qq", identifier: "mid").url) == nil, "lyrics route requires excerpt")
        check(MusicContentLink(url: MusicContentLink(kind: .track, source: "qq", identifier: "mid", excerpt: "text").url) == nil, "ordinary links cannot inject excerpt")
        check(MusicContentLink(url: MusicContentLink(kind: .lyrics, source: "qq", identifier: "mid", excerpt: String(repeating: "文", count: 150)).url) == nil, "link parser applies selection limit")
        check(MusicContentLink(url: URL(string: link.appURL.absoluteString + "&time=60")!) == nil, "lyric links do not accept seek positions")
        print("PASS \(count) lyrics sharing checks")
    }
}
