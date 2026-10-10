#if os(iOS)
import SwiftUI
import UIKit

/// Observe touches without competing with lyric scrolling, sliders or button gestures.
struct IOSPlaybackTouchObserver: UIViewRepresentable {
    let onTouchChanged: (Bool) -> Void
    let onSwipeDown: () -> Void
    var excludedBottomHeight: CGFloat = 0

    func makeUIView(context: Context) -> TouchObserverView {
        TouchObserverView()
    }

    func updateUIView(_ view: TouchObserverView, context: Context) {
        view.observer.onTouchChanged = onTouchChanged
        view.observer.onSwipeDown = onSwipeDown
        view.observer.excludedBottomHeight = excludedBottomHeight
    }

    static func dismantleUIView(_ view: TouchObserverView, coordinator: ()) {
        view.detach()
    }

    final class TouchObserverView: UIView {
        let observer = TouchObserver()
        private weak var observedWindow: UIWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            observedWindow = window
            observer.region = self
            window.addGestureRecognizer(observer)
        }

        func detach() {
            observedWindow?.removeGestureRecognizer(observer)
            observedWindow = nil
        }
    }

    final class TouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
        var onTouchChanged: (Bool) -> Void = { _ in }
        var onSwipeDown: () -> Void = {}
        weak var region: UIView?
        var excludedBottomHeight: CGFloat = 0
        private var activeTouches: Set<UITouch> = []
        private var origin: CGPoint?
        private var didReveal = false

        init() {
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let region else { return false }
            let bounds = region.bounds.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: excludedBottomHeight, right: 0))
            // Reject the header and controls before entering the recognition
            // arena, so the sheet's interactive dismissal can start immediately.
            return bounds.contains(touch.location(in: region))
        }

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let region else { return }
            let bounds = region.bounds.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: excludedBottomHeight, right: 0))
            let accepted = touches.filter { bounds.contains($0.location(in: region)) }
            guard !accepted.isEmpty else { return }
            if activeTouches.isEmpty { origin = accepted.first?.location(in: region) }
            activeTouches.formUnion(accepted)
            onTouchChanged(true)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard !didReveal, let region, let origin,
                  let touch = touches.first(where: { activeTouches.contains($0) }) else { return }
            let point = touch.location(in: region)
            let dy = point.y - origin.y
            if dy > 24, abs(point.x - origin.x) < dy {
                didReveal = true
                onSwipeDown()
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            activeTouches.subtract(touches)
            if activeTouches.isEmpty { state = .failed }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            activeTouches.subtract(touches)
            if activeTouches.isEmpty { state = .failed }
        }

        override func reset() {
            super.reset()
            activeTouches.removeAll()
            origin = nil
            didReveal = false
            onTouchChanged(false)
        }
    }
}
#endif
