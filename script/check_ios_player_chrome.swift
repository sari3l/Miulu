import Foundation

@main
struct PlayerChromeCheck {
    @MainActor
    static func main() async throws {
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

        precondition(IOSPlayerDismissalPolicy.offset(vertical: 73) == 73,
                     "The player must follow downward finger movement exactly")
        precondition(IOSPlayerDismissalPolicy.offset(vertical: 20) == 20)
        precondition(IOSPlayerDismissalPolicy.offset(vertical: -80) == 0)
        precondition(!IOSPlayerDismissalPolicy.shouldDismiss(offset: 40, predictedOffset: 60, height: 800))
        precondition(IOSPlayerDismissalPolicy.shouldDismiss(offset: 190, predictedOffset: 190, height: 800))
        precondition(IOSPlayerDismissalPolicy.shouldDismiss(offset: 35, predictedOffset: 400, height: 800))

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
        print("PASS: idle hide, scoped wake, metadata isolation, drag thresholds, overlapping interactions, deadlines, AirPlay and teardown")
    }
}
