import SwiftUI

extension View {
    /// Keep the menu on the content instead of the enclosing native List row,
    /// which otherwise draws a full-width contextual-selection outline.
    func unhighlightedContextMenu<MenuItems: View>(
        @ViewBuilder menuItems: () -> MenuItems
    ) -> some View {
        VStack(spacing: 0) {
            self.contextMenu(menuItems: menuItems)
        }
    }
}
