import SwiftUI
import Observation

@main
struct LyricsMeasurementChecks {
    @MainActor static func main() {
        let measurements = LyricsRowMeasurements()
        let portrait = LyricsRowLayoutContext(width: 390, dynamicTypeSize: .large, isInspector: false)
        let landscape = LyricsRowLayoutContext(width: 844, dynamicTypeSize: .large, isInspector: false)
        let largeText = LyricsRowLayoutContext(width: 390, dynamicTypeSize: .accessibility3, isInspector: false)
        let inspector = LyricsRowLayoutContext(width: 390, dynamicTypeSize: .large, isInspector: true)
        let line = LyricsLine(id: "1000:0", startTimeMilliseconds: 1000, original: "Original", translated: "Translation")
        precondition(measurements.height(for: line, in: portrait) == nil)
        precondition(measurements.record(42, for: line, in: portrait))
        precondition(!measurements.record(42.5, for: line, in: portrait), "Half-point measurement jitter should not rewrite the cache")
        precondition(measurements.height(for: line, in: portrait) == 42)
        precondition(measurements.record(43, for: line, in: portrait))
        for invalid in [CGFloat.zero, -1, .nan, .infinity, -.infinity] {
            precondition(!measurements.record(invalid, for: line, in: portrait))
            precondition(measurements.height(for: line, in: portrait) == 43, "Invalid geometry must preserve the last valid height")
        }
        precondition(measurements.height(for: line, in: landscape) == nil)
        precondition(measurements.height(for: line, in: largeText) == nil)
        precondition(measurements.height(for: line, in: inspector) == nil)
        let changedText = LyricsLine(id: line.id, startTimeMilliseconds: 1000, original: "A longer replacement", translated: line.translated)
        let changedTranslation = LyricsLine(id: line.id, startTimeMilliseconds: 1000, original: line.original, translated: "Changed translation")
        precondition(measurements.height(for: changedText, in: portrait) == nil)
        precondition(measurements.height(for: changedTranslation, in: portrait) == nil)
        precondition(measurements.record(43, for: changedText, in: portrait), "Equal-height changed text must have its own measurement context")
        precondition(measurements.height(for: line, in: portrait) == nil)
        precondition(measurements.record(43, for: changedText, in: landscape), "Equal-height rotation must refresh context")
        precondition(measurements.height(for: changedText, in: portrait) == nil)
        precondition(measurements.height(for: changedText, in: landscape) == 43)

        let initialGeometry = LyricsRowGeometry(height: 43, line: line, context: portrait)
        precondition(initialGeometry != LyricsRowGeometry(height: 43, line: changedText, context: portrait))
        precondition(initialGeometry != LyricsRowGeometry(height: 43, line: line, context: landscape))
        precondition(initialGeometry != LyricsRowGeometry(height: 43, line: line, context: largeText), "Geometry observation must report layout changes even if height is unchanged")
        print("PASS: measurement validity, jitter tolerance, text/translation/width/font/presentation invalidation and equal-height relayout")

        precondition(!measurements.hasStableInspectorHeight(for: line, in: inspector))
        measurements.recordInspector(regular: 42, active: 42.5, for: line, in: inspector)
        precondition(measurements.hasStableInspectorHeight(for: line, in: inspector))
        precondition(!measurements.hasStableInspectorHeight(for: line, in: portrait))
        precondition(!measurements.hasStableInspectorHeight(for: changedText, in: inspector))
        measurements.recordInspector(regular: .infinity, active: 42, for: line, in: inspector)
        precondition(measurements.hasStableInspectorHeight(for: line, in: inspector))
        measurements.recordInspector(regular: 42, active: 43, for: line, in: inspector)
        precondition(!measurements.hasStableInspectorHeight(for: line, in: inspector), "Unstable bold/regular heights must select scroll fallback")
        measurements.recordInspector(regular: 42, active: 42, for: line, in: inspector)
        measurements.retain(lineIDs: [line.id])
        precondition(measurements.height(for: changedText, in: landscape) == 43)
        precondition(measurements.hasStableInspectorHeight(for: line, in: inspector))
        measurements.retain(lineIDs: [])
        precondition(measurements.height(for: changedText, in: landscape) == nil)
        precondition(!measurements.hasStableInspectorHeight(for: line, in: inspector))
        print("PASS: inspector stability and removed-line measurement eviction")

        // These reads must not register a view dependency: a fresh row height
        // is consumed by a later scroll event and does not alter visible state.
        withObservationTracking {
            _ = measurements.height(for: line, in: portrait)
            _ = measurements.hasStableInspectorHeight(for: line, in: inspector)
        } onChange: {
            preconditionFailure("Measurement-only changes must not publish a parent view invalidation")
        }
        for height in 1...200 {
            measurements.record(CGFloat(height), for: line, in: portrait)
            measurements.recordInspector(regular: CGFloat(height), active: CGFloat(height), for: line, in: inspector)
        }
        precondition(measurements.height(for: line, in: portrait) == 200)
        precondition(measurements.hasStableInspectorHeight(for: line, in: inspector))
        print("PASS: 200 measurement-only updates remain non-observable; actual SwiftUI body counts require runtime validation")
    }
}
