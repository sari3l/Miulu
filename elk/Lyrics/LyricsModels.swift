import Foundation

nonisolated struct LyricsLine: Identifiable, Equatable, Sendable {
    /// Deterministic across parses of identical input, including duplicate
    /// timestamps. The occurrence suffix distinguishes simultaneous lines.
    let id: String
    let startTimeMilliseconds: Int
    let original: String
    let translated: String?

    var startTime: TimeInterval {
        TimeInterval(startTimeMilliseconds) / 1_000
    }

    var text: String { original }
    var translation: String? { translated }
}

nonisolated struct LyricsDocument: Equatable, Sendable {
    let lines: [LyricsLine]
    /// Used only when the source contains no valid timestamped lyric lines.
    let plainText: String?
    let translatedPlainText: String?

    init(
        lines: [LyricsLine],
        plainText: String? = nil,
        translatedPlainText: String? = nil
    ) {
        self.lines = lines.enumerated().sorted { lhs, rhs in
            if lhs.element.startTimeMilliseconds != rhs.element.startTimeMilliseconds {
                return lhs.element.startTimeMilliseconds < rhs.element.startTimeMilliseconds
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
        self.plainText = plainText
        self.translatedPlainText = translatedPlainText
    }

    static func parse(original: String, translated: String? = nil) -> LyricsDocument {
        LRCParser.parse(original: original, translated: translated)
    }

    /// Returns the last line whose start is not later than `time`.
    /// An upper-bound binary search intentionally selects the last occurrence
    /// when the document contains duplicate timestamps.
    func currentLine(atMilliseconds time: Int) -> LyricsLine? {
        guard !lines.isEmpty, time >= lines[0].startTimeMilliseconds else {
            return nil
        }

        var lowerBound = 0
        var upperBound = lines.count
        while lowerBound < upperBound {
            let middle = lowerBound + (upperBound - lowerBound) / 2
            if lines[middle].startTimeMilliseconds <= time {
                lowerBound = middle + 1
            } else {
                upperBound = middle
            }
        }
        return lines[lowerBound - 1]
    }

    func currentLine(at time: TimeInterval) -> LyricsLine? {
        guard time.isFinite else { return nil }
        let milliseconds = time * 1_000
        guard milliseconds >= TimeInterval(Int.min),
              milliseconds <= TimeInterval(Int.max)
        else {
            return nil
        }
        return currentLine(atMilliseconds: Int(milliseconds.rounded(.down)))
    }
}

nonisolated enum LRCParser {
    static func parse(original: String, translated: String? = nil) -> LyricsDocument {
        let originalTrack = ParsedTrack.parse(original)
        let translatedTrack = translated.map(ParsedTrack.parse)

        guard !originalTrack.entries.isEmpty else {
            return LyricsDocument(
                lines: [],
                plainText: originalTrack.plainText,
                translatedPlainText: translatedTrack?.plainText
            )
        }

        let translations: [TimestampOccurrence: String] = Dictionary(
            uniqueKeysWithValues: (translatedTrack?.entries ?? []).compactMap {
                entry -> (TimestampOccurrence, String)? in
                guard entry.text != "//" else { return nil }
                return (
                    TimestampOccurrence(
                        timestamp: entry.timestamp,
                        occurrence: entry.occurrence
                    ),
                    entry.text
                )
            }
        )
        let lines = originalTrack.entries.map { entry in
            let key = TimestampOccurrence(
                timestamp: entry.timestamp,
                occurrence: entry.occurrence
            )
            return LyricsLine(
                id: "\(entry.timestamp):\(entry.occurrence)",
                startTimeMilliseconds: entry.timestamp,
                original: entry.text,
                translated: translations[key]
            )
        }
        return LyricsDocument(lines: lines)
    }
}

private nonisolated struct TimestampOccurrence: Hashable, Sendable {
    let timestamp: Int
    let occurrence: Int
}

private nonisolated struct ParsedEntry: Sendable {
    let timestamp: Int
    let occurrence: Int
    let text: String
    let sequence: Int
}

private nonisolated struct ParsedTrack: Sendable {
    let entries: [ParsedEntry]
    let plainText: String?

    static func parse(_ rawValue: String) -> ParsedTrack {
        let normalized = rawValue
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return ParsedTrack(entries: [], plainText: nil)
        }

        var pendingEntries: [(timestamp: Int, text: String, sequence: Int)] = []
        var plainLines: [String] = []
        var offset = 0
        var sequence = 0

        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let scanned = scanLeadingTags(in: line)
            if scanned.tags.isEmpty {
                guard !line.hasPrefix("[") else { continue }
                plainLines.append(line)
                continue
            }

            var timestamps: [Int] = []
            var isMetadataOnly = true
            var hasInvalidTag = false
            for tag in scanned.tags {
                if let timestamp = parseTimestamp(tag) {
                    timestamps.append(timestamp)
                    isMetadataOnly = false
                } else if let parsedOffset = parseOffset(tag) {
                    offset = parsedOffset
                } else if isMetadata(tag) {
                    continue
                } else {
                    hasInvalidTag = true
                }
            }

            if !timestamps.isEmpty {
                let text = scanned.remainder.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !hasInvalidTag else { continue }
                for timestamp in timestamps {
                    pendingEntries.append((timestamp, text, sequence))
                    sequence += 1
                }
            } else if isMetadataOnly {
                // Metadata (including offset) is intentionally omitted from
                // plain-text fallback.
                continue
            }
            // Bracketed lines that are neither timestamps nor known metadata
            // are malformed LRC and are deliberately skipped.
        }

        guard !pendingEntries.isEmpty else {
            let plain = plainLines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return ParsedTrack(entries: [], plainText: plain.isEmpty ? nil : plain)
        }

        var occurrences: [Int: Int] = [:]
        let entries = pendingEntries.compactMap { pending -> ParsedEntry? in
            let (offsetTimestamp, overflow) = pending.timestamp
                .addingReportingOverflow(offset)
            guard !overflow else { return nil }
            let adjustedTimestamp = max(0, offsetTimestamp)
            let occurrence = occurrences[adjustedTimestamp, default: 0]
            occurrences[adjustedTimestamp] = occurrence + 1
            return ParsedEntry(
                timestamp: adjustedTimestamp,
                occurrence: occurrence,
                text: pending.text,
                sequence: pending.sequence
            )
        }.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
            return $0.sequence < $1.sequence
        }
        return ParsedTrack(entries: entries, plainText: nil)
    }

    private static func scanLeadingTags(in line: String) -> (tags: [String], remainder: String) {
        var tags: [String] = []
        var cursor = line.startIndex
        while cursor < line.endIndex, line[cursor] == "[" {
            guard let closingBracket = line[cursor...].firstIndex(of: "]") else {
                return (tags, String(line[cursor...]))
            }
            let contentStart = line.index(after: cursor)
            tags.append(String(line[contentStart..<closingBracket]))
            cursor = line.index(after: closingBracket)
        }
        return (tags, String(line[cursor...]))
    }

    private static func parseTimestamp(_ rawTag: String) -> Int? {
        let tag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let minutes = Int(parts[0]),
              minutes >= 0
        else {
            return nil
        }

        let secondParts = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(secondParts.count),
              let seconds = Int(secondParts[0]),
              (0..<60).contains(seconds)
        else {
            return nil
        }

        var fractionMilliseconds = 0
        if secondParts.count == 2 {
            let fraction = secondParts[1]
            guard (1...3).contains(fraction.count),
                  let value = Int(fraction)
            else {
                return nil
            }
            switch fraction.count {
            case 1: fractionMilliseconds = value * 100
            case 2: fractionMilliseconds = value * 10
            default: fractionMilliseconds = value
            }
        }

        let (minuteMilliseconds, minuteOverflow) = minutes.multipliedReportingOverflow(by: 60_000)
        let (secondMilliseconds, secondOverflow) = seconds.multipliedReportingOverflow(by: 1_000)
        guard !minuteOverflow, !secondOverflow else { return nil }
        let (wholeMilliseconds, wholeOverflow) = minuteMilliseconds
            .addingReportingOverflow(secondMilliseconds)
        let (result, fractionOverflow) = wholeMilliseconds
            .addingReportingOverflow(fractionMilliseconds)
        return wholeOverflow || fractionOverflow ? nil : result
    }

    private static func parseOffset(_ rawTag: String) -> Int? {
        let parts = rawTag.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() == "offset"
        else {
            return nil
        }
        return Int(parts[1].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func isMetadata(_ rawTag: String) -> Bool {
        let name = rawTag.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return name.map(metadataTags.contains) ?? false
    }

    private static let metadataTags: Set<String> = [
        "al", "ar", "au", "by", "length", "re", "ti", "ve", "offset",
    ]
}
