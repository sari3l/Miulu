import SwiftUI

nonisolated struct LyricsRowLayoutContext: Equatable {
    let width: CGFloat
    let dynamicTypeSize: DynamicTypeSize
    let isInspector: Bool
}

/// Include the inputs as well as height so equal-height relayouts still report
/// a fresh measurement after rotation, text replacement or a font-size change.
nonisolated struct LyricsRowGeometry: Equatable {
    let height: CGFloat
    let line: LyricsLine
    let context: LyricsRowLayoutContext
}

/// Geometry is input to the next scroll event, not visible view state. Keeping
/// it outside Observation avoids publishing a whole lyrics-page update for
/// every row that the lazy stack measures while finding its initial target.
@MainActor
final class LyricsRowMeasurements {
    private struct Key: Equatable {
        let original: String
        let translated: String?
        let context: LyricsRowLayoutContext

        init(_ line: LyricsLine, _ context: LyricsRowLayoutContext) {
            original = line.original
            translated = line.translated
            self.context = context
        }
    }

    private struct Height {
        let key: Key
        let value: CGFloat
    }

    private struct InspectorHeights {
        let key: Key
        let regular: CGFloat
        let active: CGFloat
    }

    private var rows: [LyricsLine.ID: Height] = [:]
    private var inspector: [LyricsLine.ID: InspectorHeights] = [:]

    @discardableResult
    func record(_ height: CGFloat, for line: LyricsLine, in context: LyricsRowLayoutContext) -> Bool {
        guard height.isFinite, height > 0 else { return false }
        let key = Key(line, context)
        if let previous = rows[line.id], previous.key == key,
           abs(previous.value - height) <= 0.5 { return false }
        rows[line.id] = Height(key: key, value: height)
        return true
    }

    func height(for line: LyricsLine, in context: LyricsRowLayoutContext) -> CGFloat? {
        guard let height = rows[line.id], height.key == Key(line, context) else { return nil }
        return height.value
    }

    func recordInspector(regular: CGFloat, active: CGFloat, for line: LyricsLine, in context: LyricsRowLayoutContext) {
        guard regular.isFinite, active.isFinite, regular > 0, active > 0 else { return }
        inspector[line.id] = InspectorHeights(key: Key(line, context), regular: regular, active: active)
    }

    func hasStableInspectorHeight(for line: LyricsLine, in context: LyricsRowLayoutContext) -> Bool {
        guard let height = inspector[line.id], height.key == Key(line, context) else { return false }
        return abs(height.regular - height.active) <= 0.5
    }

    func retain(lineIDs: Set<LyricsLine.ID>) {
        rows = rows.filter { lineIDs.contains($0.key) }
        inspector = inspector.filter { lineIDs.contains($0.key) }
    }
}
