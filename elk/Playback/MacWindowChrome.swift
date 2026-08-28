#if os(macOS)
import AppKit
import SwiftUI

enum MacWindowChrome {
    static let libraryMinSize = NSSize(width: 980, height: 600)
    static let compactSize = NSSize(width: 340, height: 400)
    static let compactMinSize = NSSize(width: 300, height: 340)

    private static var libraryFrame: NSRect?
    private static var currentChrome: MacChrome = .library

    static func apply(_ chrome: MacChrome) {
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else { return }
        currentChrome = chrome
        switch chrome {
        case .library:
            window.isMovableByWindowBackground = false
            window.minSize = libraryMinSize
            window.maxSize = NSSize(width: 12_000, height: 12_000)
            restoreLibraryFrame(window)
        case .nowPlaying:
            window.isMovableByWindowBackground = true
            window.minSize = libraryMinSize
            window.maxSize = NSSize(width: 12_000, height: 12_000)
        case .compact:
            if libraryFrame == nil { libraryFrame = window.frame }
            window.isMovableByWindowBackground = true
            window.minSize = compactMinSize
            window.maxSize = compactSize
            var frame = window.frame
            frame.origin.y += frame.height - compactSize.height
            frame.origin.x += (frame.width - compactSize.width) / 2
            frame.size = compactSize
            window.setFrame(frame, display: true, animate: true)
        }
        hideTitleLine(window)
    }

    static func hideTitleLine(_ window: NSWindow) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.styleMask.insert(.fullSizeContentView)
        window.standardWindowButton(.closeButton)?.isHidden = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = false
        window.standardWindowButton(.zoomButton)?.isHidden = false
        // Keep the toolbar available for native library and now-playing controls.
        // Compact hides it while the transparent titlebar preserves full-bleed artwork.
        window.toolbar?.isVisible = currentChrome != .compact
        applyToolbarItemVisibility(window)
    }

    private static func applyToolbarItemVisibility(_ window: NSWindow) {
        window.toolbar?.items.forEach { item in
            let id = item.itemIdentifier.rawValue.lowercased()
            let hide: Bool
            if id.contains("sidebar") {
                hide = currentChrome != .library
            } else if id.contains("title") {
                hide = true
            } else if id.contains("search") {
                hide = currentChrome != .library
            } else {
                hide = currentChrome == .compact
            }
            if item.isHidden != hide {
                item.isHidden = hide
            }
        }
    }

    private static func restoreLibraryFrame(_ window: NSWindow) {
        guard let libraryFrame else { return }
        window.setFrame(libraryFrame, display: true, animate: true)
        self.libraryFrame = nil
    }
}

struct WindowTitleLineHider: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        TitleLineView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? TitleLineView)?.hideIfNeeded()
    }

    private final class TitleLineView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            hideIfNeeded()
        }

        func hideIfNeeded() {
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window else { return }
                MacWindowChrome.hideTitleLine(window)
                DispatchQueue.main.async {
                    MacWindowChrome.hideTitleLine(window)
                }
            }
        }
    }
}
#endif
