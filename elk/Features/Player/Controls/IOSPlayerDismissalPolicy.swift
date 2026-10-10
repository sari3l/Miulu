import Foundation

enum IOSPlayerDismissalPolicy {
    static func shouldDismiss(offset: CGFloat, predictedOffset: CGFloat, height: CGFloat) -> Bool {
        guard height > 0 else { return false }
        // A short slow drag always cancels. A deliberate flick can finish
        // earlier, but tiny movements cannot dismiss.
        return offset >= height * 0.22
            || (offset >= 40 && predictedOffset >= height * 0.35)
    }
}
