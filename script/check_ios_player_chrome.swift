import Foundation

@main
struct PlayerChromeCheck {
    @MainActor
    static func main() async throws {
        for height: CGFloat in [667, 844, 874] {
            precondition(!IOSPlayerDismissalPolicy.shouldDismiss(offset: 70, predictedOffset: 70, height: height), "Short slow handle drag must return to full screen")
            precondition(IOSPlayerDismissalPolicy.shouldDismiss(offset: 300, predictedOffset: 300, height: height), "Long handle drag must dismiss even after holding still")
            precondition(IOSPlayerDismissalPolicy.shouldDismiss(offset: 80, predictedOffset: 500, height: height), "Deliberate downward flick can finish a dismissal")
            precondition(!IOSPlayerDismissalPolicy.shouldDismiss(offset: 3, predictedOffset: 500, height: height), "Small accidental movement cannot dismiss")
            precondition(!IOSPlayerDismissalPolicy.shouldDismiss(offset: 0, predictedOffset: -500, height: height), "Upward motion cannot dismiss")
        }
        let chrome = IOSPlaybackChromeState(idleDelay: .milliseconds(160))
        chrome.setAutoHideEnabled(true)
        try await Task.sleep(for: .milliseconds(240))
        precondition(!chrome.isVisible, "Idle lyrics should hide controls")

        chrome.setInteracting(.touch, active: true, revealsControls: false)
        precondition(!chrome.isVisible, "Touching without a downward lyric swipe must not reveal controls")
        chrome.setInteracting(.touch, active: false, revealsControls: false)
        chrome.setInteracting(.menu, active: true, revealsControls: false)
        precondition(!chrome.isVisible, "A metadata menu must not reveal the hidden controls")
        chrome.setInteracting(.menu, active: false, revealsControls: false)

        chrome.wake()
        precondition(chrome.isVisible, "A downward lyric swipe should reveal controls immediately")
        chrome.setInteracting(.scrubbing, active: true)
        try await Task.sleep(for: .milliseconds(240))
        precondition(chrome.isVisible, "A held slider must not disappear")
        chrome.setInteracting(.menu, active: true)
        chrome.setInteracting(.scrubbing, active: false)
        try await Task.sleep(for: .milliseconds(240))
        precondition(chrome.isVisible, "Closing one interaction must not release another")
        chrome.setInteracting(.menu, active: false)
        try await Task.sleep(for: .milliseconds(240))
        precondition(!chrome.isVisible, "Dismissed menus restart the idle deadline")

        chrome.wake()
        try await Task.sleep(for: .milliseconds(100))
        chrome.wake()
        try await Task.sleep(for: .milliseconds(100))
        precondition(chrome.isVisible, "The old deadline must not hide newly awakened controls")
        chrome.setAutoHideEnabled(false)
        try await Task.sleep(for: .milliseconds(240))
        precondition(chrome.isVisible, "Paused, queue, accessibility and background states stay visible")

        chrome.setAutoHideEnabled(true)
        chrome.setInteracting(.routePicker, active: true)
        try await Task.sleep(for: .milliseconds(240))
        precondition(chrome.isVisible, "AirPlay presentation suspends the deadline")
        chrome.stop()
        try await Task.sleep(for: .milliseconds(240))
        precondition(chrome.isVisible, "Closing the player cancels pending work")
        chrome.setAutoHideEnabled(true)
        try await Task.sleep(for: .milliseconds(240))
        precondition(!chrome.isVisible, "Reopening starts without stale interaction holds")
        chrome.stop()
        print("PASS: dismissal intent, idle hide, scoped wake, metadata isolation, overlapping interactions, deadlines, AirPlay and teardown")
    }
}
