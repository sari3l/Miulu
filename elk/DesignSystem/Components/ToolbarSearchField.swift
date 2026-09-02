import SwiftUI

struct ToolbarSearchField: View {
    @Binding private var text: String

    private let prompt: LocalizedStringKey
    private let clearAccessibilityLabel: LocalizedStringKey?
    private let onSubmit: (() -> Void)?

    init(
        text: Binding<String>,
        prompt: LocalizedStringKey,
        clearAccessibilityLabel: LocalizedStringKey? = nil,
        onSubmit: (() -> Void)? = nil
    ) {
        _text = text
        self.prompt = prompt
        self.clearAccessibilityLabel = clearAccessibilityLabel
        self.onSubmit = onSubmit
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            textField

            if let clearAccessibilityLabel {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(text.isEmpty ? 0 : 1)
                .allowsHitTesting(!text.isEmpty)
                .accessibilityHidden(text.isEmpty)
                .accessibilityLabel(Text(clearAccessibilityLabel))
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 220, height: 28)
        .background(.regularMaterial, in: Capsule())
    }

    @ViewBuilder
    private var textField: some View {
        if let onSubmit {
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .onSubmit(onSubmit)
        } else {
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
        }
    }
}
