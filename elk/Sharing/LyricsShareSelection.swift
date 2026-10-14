import Foundation

nonisolated enum LyricsShareText {
    static let characterLimit = 149

    static func characterCount(_ text: String) -> Int {
        text.filter { !$0.isNewline }.count
    }

    static func isValid(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && characterCount(text) <= characterLimit
            && text.utf8.count <= 4096
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) && $0 != "\n" }
    }
}

nonisolated struct LyricsShareLine: Identifiable, Equatable, Sendable {
    let id: String
    let text: String
}

/// A share session owns a fixed document. Playback never changes this selection.
nonisolated struct LyricsShareSelection: Equatable, Sendable {
    enum TapResult { case selected, needsReplacement, lineTooLong }
    let lines: [LyricsShareLine]
    private(set) var range: ClosedRange<Int>?
    private(set) var pendingReplacement: Int?

    init(lines: [LyricsShareLine], initialLineID: String? = nil) {
        self.lines = lines
        if let initialLineID, let index = lines.firstIndex(where: { $0.id == initialLineID }),
           LyricsShareText.isValid(lines[index].text) {
            range = index...index
        }
    }

    var selectedLines: [LyricsShareLine] { range.map { Array(lines[$0]) } ?? [] }
    var text: String { selectedLines.map(\.text).joined(separator: "\n") }
    var characterCount: Int { LyricsShareText.characterCount(text) }
    var canShare: Bool { LyricsShareText.isValid(text) }
    func contains(_ id: String) -> Bool { selectedLines.contains { $0.id == id } }

    @discardableResult mutating func tap(_ id: String) -> TapResult {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return .selected }
        pendingReplacement = nil
        guard LyricsShareText.isValid(lines[index].text) else { return .lineTooLong }
        guard let range else { self.range = index...index; return .selected }
        if range.contains(index) {
            self.range = range.count == 1 ? nil : index...index
            return .selected
        }
        let candidate = min(range.lowerBound, index)...max(range.upperBound, index)
        let text = lines[candidate].map(\.text).joined(separator: "\n")
        guard LyricsShareText.isValid(text) else {
            pendingReplacement = index
            return .needsReplacement
        }
        self.range = candidate
        return .selected
    }

    mutating func cancelReplacement() { pendingReplacement = nil }
    mutating func replace() {
        guard let pendingReplacement else { return }
        range = pendingReplacement...pendingReplacement
        self.pendingReplacement = nil
    }
}

extension LyricsDocument {
    var shareLines: [LyricsShareLine] {
        if !lines.isEmpty {
            return lines.filter { !$0.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { LyricsShareLine(id: $0.id, text: $0.original) }
        }
        return (plainText ?? "").components(separatedBy: .newlines).enumerated().compactMap { index, text in
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return LyricsShareLine(id: "plain:\(index)", text: text)
        }
    }
}
