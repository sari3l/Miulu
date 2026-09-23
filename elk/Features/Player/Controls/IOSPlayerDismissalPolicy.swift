import Foundation

/// Keep direct manipulation separate from the settling animation.
nonisolated enum IOSPlayerDismissalPolicy {
    static func offset(vertical: CGFloat) -> CGFloat {
        // A drag already started on the dismissal handle. Lateral movement must
        // not suddenly reset its vertical offset when the finger changes angle.
        max(0, vertical)
    }

    static func shouldDismiss(offset: CGFloat, predictedOffset: CGFloat, height: CGFloat) -> Bool {
        offset > min(180, height * 0.22) || (offset > 24 && predictedOffset > height * 0.38)
    }
}
