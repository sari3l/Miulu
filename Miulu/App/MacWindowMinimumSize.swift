#if os(macOS)
import AppKit
import SwiftUI

/// Constrains the window frame without imposing a minimum on SwiftUI content.
struct MacWindowMinimumSize: NSViewRepresentable {
    let width: CGFloat
    let height: CGFloat

    func makeNSView(context: Context) -> WindowView { WindowView() }

    func updateNSView(_ view: WindowView, context: Context) {
        view.minimumSize = NSSize(width: width, height: height)
        // Let SwiftUI finish attaching and configuring the window first.
        DispatchQueue.main.async { [weak view] in view?.applyMinimumSize() }
    }

    static func dismantleNSView(_ view: WindowView, coordinator: ()) {
        view.isActive = false
        view.removeConstraints()
    }

    final class WindowView: NSView {
        var minimumSize = NSSize.zero
        var isActive = true
        private weak var constrainedContentView: NSView?
        private var widthConstraint: NSLayoutConstraint?
        private var heightConstraint: NSLayoutConstraint?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow { removeConstraints() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.applyMinimumSize() }
        }

        func applyMinimumSize() {
            guard isActive, let window, let contentView = window.contentView else { return }
            window.minSize = minimumSize

            // AppKit ignores minSize when Auto Layout controls the window.
            // Constrain only its outer host, leaving SwiftUI's layout proposals
            // and the playback overlay's safe-area behavior untouched.
            if constrainedContentView !== contentView {
                removeConstraints()
                constrainedContentView = contentView
                widthConstraint = contentView.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
                heightConstraint = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
                widthConstraint?.identifier = "elk.window.minimumWidth"
                heightConstraint?.identifier = "elk.window.minimumHeight"
            }
            let contentSize = window.contentRect(forFrameRect: NSRect(origin: .zero, size: minimumSize)).size
            widthConstraint?.constant = contentSize.width
            heightConstraint?.constant = contentSize.height
            widthConstraint?.isActive = true
            heightConstraint?.isActive = true

            // A restored/default frame can be smaller than the new minimum.
            guard !window.styleMask.contains(.fullScreen), !window.inLiveResize else { return }
            var frame = window.frame
            let height = max(frame.height, minimumSize.height)
            frame.origin.y -= height - frame.height
            frame.size = NSSize(width: max(frame.width, minimumSize.width), height: height)
            if frame != window.frame { window.setFrame(frame, display: true) }
        }

        func removeConstraints() {
            widthConstraint?.isActive = false
            heightConstraint?.isActive = false
            widthConstraint = nil
            heightConstraint = nil
            constrainedContentView = nil
        }
    }
}
#endif
