#if os(iOS)
import SwiftUI
import UIKit

/// UIKit exposes menu dismissal callbacks, so an open menu can suspend idle hiding.
struct IOSPlayerMenuButton: UIViewRepresentable {
    var title: String?
    var symbol: String?
    let accessibilityTitle: String
    var onPresentationChange: (Bool) -> Void = { _ in }
    let makeMenu: () -> UIMenu

    func makeUIView(context: Context) -> ObservedMenuButton {
        let button = ObservedMenuButton(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.tintColor = .label
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak button] completion in
            completion(button?.makeMenu?().children ?? [])
        }])
        return button
    }

    func updateUIView(_ button: ObservedMenuButton, context: Context) {
        if button.title(for: .normal) != title {
            button.setTitle(title, for: .normal)
        }
        if button.configuredSymbol != symbol {
            button.setImage(symbol.flatMap { UIImage(systemName: $0) }, for: .normal)
            button.configuredSymbol = symbol
        }
        let contentSizeCategory = button.traitCollection.preferredContentSizeCategory
        if button.configuredContentSizeCategory != contentSizeCategory {
            button.titleLabel?.font = .preferredFont(forTextStyle: .caption1, compatibleWith: button.traitCollection)
            button.configuredContentSizeCategory = contentSizeCategory
        }
        if button.accessibilityLabel != accessibilityTitle {
            button.accessibilityLabel = accessibilityTitle
        }
        // Menu membership can touch the library. Resolve it only when opened,
        // using the latest closure, so playback/geometry updates stay cheap.
        button.makeMenu = makeMenu
        button.onPresentationChange = onPresentationChange
    }

    final class ObservedMenuButton: UIButton {
        fileprivate var configuredSymbol: String?
        fileprivate var configuredContentSizeCategory: UIContentSizeCategory?
        var makeMenu: (() -> UIMenu)?
        var onPresentationChange: (Bool) -> Void = { _ in }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            onPresentationChange(true)
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            if let animator {
                animator.addCompletion { [weak self] in self?.onPresentationChange(false) }
            } else {
                onPresentationChange(false)
            }
        }
    }
}
#endif
