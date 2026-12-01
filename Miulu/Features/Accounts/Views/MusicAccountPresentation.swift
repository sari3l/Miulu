import SwiftUI

extension View {
    func musicAccountPresentation<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        sheet(item: item, content: content)
    }
}

#if os(iOS)
extension View {
    func fixedMusicAccountSheet(height: CGFloat) -> some View {
        presentationSizing(.page)
            .presentationDetents([.height(height)])
            .presentationDragIndicator(.hidden)
            .presentationContentInteraction(.scrolls)
            .interactiveDismissDisabled()
    }
}
#endif
