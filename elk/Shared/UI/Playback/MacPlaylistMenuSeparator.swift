#if os(macOS)
import AppKit

/// Keep the creation symbol visible when macOS automatically hides menu
/// images, and style only the separator following playlist creation.
@MainActor
final class MacPlaylistMenuSeparator: NSObject {
    private static let observer = MacPlaylistMenuSeparator()

    static func install() {
        _ = observer
    }

    private override init() {
        super.init()
        // Menu tracking runs on the main thread. Keep one observer for the
        // app's lifetime without retaining any menus or views.
        // SwiftUI may populate a submenu after tracking has already begun.
        for name in [NSMenu.didBeginTrackingNotification, NSMenu.didAddItemNotification,
                     NSMenu.didChangeItemNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(menuDidChange(_:)),
                name: name, object: nil)
        }
    }

    @objc private func menuDidChange(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu else { return }
        Self.style(menu)
    }

    static func style(_ menu: NSMenu) {
        let items = menu.items
        if let index = items.firstIndex(where: {
            $0.accessibilityIdentifier() == "playlist-create" || $0.title == "创建歌单"
        }) {
            let create = items[index]
            if items.indices.contains(index + 1) {
                let separator = items[index + 1]
                if separator.isSeparatorItem {
                    let divider = NSMenuItem()
                    divider.isEnabled = false
                    divider.view = PlaylistSeparatorView()
                    menu.removeItem(separator)
                    menu.insertItem(divider, at: index + 1)
                }
            }
            if create.image == nil {
                let symbol = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
                symbol?.isTemplate = true
                create.image = symbol
            }
            if #available(macOS 27.0, *) {
                create.preferredImageVisibility = .visible
            }
        }
        for item in items {
            if let submenu = item.submenu { style(submenu) }
        }
    }

    private final class PlaylistSeparatorView: NSView {
        init() {
            super.init(frame: NSRect(x: 0, y: 0, width: 1, height: 10))
            autoresizingMask = [.width]
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.secondaryLabelColor.setFill()
            NSRect(x: 12, y: bounds.midY - 1, width: max(0, bounds.width - 24), height: 2).fill()
        }
    }
}
#endif
