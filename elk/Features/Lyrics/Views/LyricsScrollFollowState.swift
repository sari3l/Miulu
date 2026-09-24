import SwiftUI

/// A touch is not manual browsing until it actually scrolls the lyrics.
struct LyricsScrollFollowState {
    enum Action {
        case none, suspend, resumeImmediately
    }

    private(set) var isManuallyBrowsing = false
    private(set) var isScrollInFlight = false
    private(set) var resumeTrigger = 0

    mutating func scrollPhaseChanged(from oldPhase: ScrollPhase, to phase: ScrollPhase) -> Action {
        switch phase {
        case .tracking:
            if isManuallyBrowsing {
                isScrollInFlight = true
                resumeTrigger &+= 1
            }
        case .interacting, .decelerating:
            isManuallyBrowsing = true
            isScrollInFlight = true
            resumeTrigger &+= 1
            return .suspend
        case .idle:
            if isManuallyBrowsing {
                isScrollInFlight = false
                resumeTrigger &+= 1
            } else if oldPhase == .tracking {
                // A tap can interrupt a programmatic scroll without starting a drag.
                return .resumeImmediately
            }
        case .animating:
            break
        }
        return .none
    }

    func canResume(after trigger: Int) -> Bool {
        isManuallyBrowsing && !isScrollInFlight && resumeTrigger == trigger
    }

    mutating func resumeAutomatically() {
        isManuallyBrowsing = false
        isScrollInFlight = false
        resumeTrigger &+= 1
    }
}
