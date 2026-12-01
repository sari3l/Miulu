import Foundation

nonisolated enum MiuluWidgetLyricExcerpt {
    static func lines(_ timedLines: [String], plainText: String?,
                      trackTitle: String? = nil, artistName: String? = nil) -> [String] {
        let rawLines = timedLines.isEmpty ? (plainText?.components(separatedBy: .newlines) ?? []) : timedLines
        let indices = contentIndices(in: rawLines, trackTitle: trackTitle, artistName: artistName)
        var result: [String] = []
        for index in indices {
            let value = String(rawLines[index].trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
            guard result.last != value else { continue }
            result.append(value)
            if result.count == 3 { break }
        }
        return result
    }

    /// Keep original indices so playback can filter metadata without changing
    /// timestamp identity or collapsing repeated chorus lines at different times.
    static func contentIndices(in rawLines: [String], trackTitle: String? = nil,
                               artistName: String? = nil) -> [Int] {
        let source = rawLines.enumerated().compactMap { index, raw -> (index: Int, text: String)? in
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty || text == "//" || isStandaloneRoleLabel(text) ? nil : (index, text)
        }
        let title = normalized(trackTitle ?? "")
        let artist = normalized(artistName ?? "")
        var result: [Int] = []
        for (position, item) in source.enumerated() {
            let value = item.text
            guard !isCredit(value) else { continue }
            // Provider LRC often starts with "Title - Artist (English alias)".
            // Remove this metadata only before the first actual lyric. A real
            // lyric that happens to equal the song title remains valid text.
            if result.isEmpty, !title.isEmpty {
                if isTitleArtistHeader(value, title: title, artist: artist) { continue }
                if normalized(value) == title, source.indices.contains(position + 1),
                   isCredit(source[position + 1].text) { continue }
            }
            result.append(item.index)
        }
        return result
    }

    private static func isTitleArtistHeader(_ value: String, title: String, artist: String) -> Bool {
        guard !artist.isEmpty else { return false }
        let value = normalized(value)
        guard value.hasPrefix(title) else { return false }
        var remainder = value.dropFirst(title.count).trimmingCharacters(in: .whitespaces)
        // QQ may append a version/cover description to the title before the
        // artist separator. Consume one complete parenthetical group only.
        if remainder.first == "(" {
            guard let afterDescription = droppingParentheticalPrefix(remainder) else { return false }
            remainder = afterDescription
        }
        guard let separator = remainder.first, "-–—|/".contains(separator) else { return false }
        let credit = remainder.dropFirst().trimmingCharacters(in: .whitespaces)
        guard credit.hasPrefix(artist) else { return false }
        let alias = credit.dropFirst(artist.count).trimmingCharacters(in: .whitespaces)
        if alias.isEmpty { return true }
        // An optional alias must consume the rest of the line, so a real lyric
        // starting with the same title/artist words cannot be discarded.
        return droppingParentheticalPrefix(alias)?.isEmpty == true
    }

    private static func droppingParentheticalPrefix(_ value: String) -> String? {
        guard value.first == "(" else { return nil }
        var depth = 0
        for index in value.indices {
            if value[index] == "(" { depth += 1 }
            if value[index] == ")" {
                depth -= 1
                if depth == 0 {
                    return value[value.index(after: index)...].trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return nil
    }

    private static func isStandaloneRoleLabel(_ value: String) -> Bool {
        // QQ duet lyrics insert role-only timed lines between actual verses.
        // Match the complete label, never a prefix of "男：实际歌词".
        guard value.last == ":" || value.last == "：" else { return false }
        let role = value.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        return ["男", "女", "合", "合唱"].contains(role)
    }

    private static func isCredit(_ value: String) -> Bool {
        // Playback selection may run frequently. Ordinary lyric lines need no
        // ICU text transform just to rule out a short metadata prefix.
        guard let first = value.first,
              "作编編制製词詞曲混母录錄发發出监監版lcLCｌｃＬＣ".contains(first) else { return false }
        let prefixes = ["作词", "作曲", "编曲", "制作人", "词:", "曲:",
                        "混音", "母带", "录音", "发行", "出品", "监制", "版权所有", "lyrics by", "composed by"]
        let value = normalized(String(value.prefix(16)))
        return prefixes.contains(where: value.hasPrefix)
    }

    private static func normalized(_ value: String) -> String {
        let simplified = value.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? value
        return simplified.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
