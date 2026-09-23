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
        return button
    }

    func updateUIView(_ button: ObservedMenuButton, context: Context) {
        button.setTitle(title, for: .normal)
        button.setImage(symbol.flatMap { UIImage(systemName: $0) }, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: .caption1)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.tintColor = .label
        button.accessibilityLabel = accessibilityTitle
        button.menu = makeMenu()
        button.onPresentationChange = onPresentationChange
    }

    final class ObservedMenuButton: UIButton {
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
