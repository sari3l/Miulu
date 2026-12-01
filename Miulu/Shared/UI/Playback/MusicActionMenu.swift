import SwiftUI
#if os(iOS)
import UIKit
#endif

struct MusicMenuItem: Identifiable {
    let id: String
    var title: String = ""
    var subtitle: String?
    var symbol: String = ""
    var disabled = false
    var destructive = false
    var inline = false
    var quick = false
    var children: [MusicMenuItem] = []
    var action: (() -> Void)?
    var deferred: (@MainActor @Sendable () async -> [MusicMenuItem])?

    static func button(_ title: String, _ symbol: String, subtitle: String? = nil, id: String? = nil, disabled: Bool = false,
                       destructive: Bool = false, action: @escaping () -> Void) -> Self {
        Self(id: id ?? title, title: title, subtitle: subtitle, symbol: symbol, disabled: disabled, destructive: destructive, action: action)
    }
    static func group(_ id: String, quick: Bool = false, _ children: [Self]) -> Self {
        Self(id: id, inline: true, quick: quick, children: children)
    }
    static func deferred(_ id: String, load: @escaping @MainActor @Sendable () async -> [Self]) -> Self {
        Self(id: id, deferred: load)
    }
    static func submenu(_ title: String, _ symbol: String, _ children: [Self]) -> Self {
        Self(id: title, title: title, symbol: symbol, children: children)
    }
#if os(iOS)
    var uiElement: UIMenuElement {
        if let deferred {
            return UIDeferredMenuElement.uncached { completion in
                Task { @MainActor in completion(await deferred().map(\.uiElement)) }
            }
        }
        if let action {
            let item = UIAction(title: title, image: UIImage(systemName: symbol),
                                attributes: (disabled ? UIMenuElement.Attributes.disabled : []).union(destructive ? .destructive : [])) { _ in action() }
            item.subtitle = subtitle
            return item
        }
        let menu = UIMenu(title: title, image: symbol.isEmpty ? nil : UIImage(systemName: symbol),
                         options: inline ? .displayInline : [], children: children.map(\.uiElement))
        if quick { menu.preferredElementSize = .medium }
        return menu
    }
#endif
}

struct MusicMenuItems: View {
    let items: [MusicMenuItem]
    var body: some View {
        ForEach(items) { item in
            if let deferred = item.deferred {
                DeferredMusicMenuItems(load: { await deferred() })
            } else if let action = item.action {
                Button(role: item.destructive ? .destructive : nil, action: action) {
                    Label {
                        Text(item.title)
                        if let subtitle = item.subtitle { Text(subtitle) }
                    } icon: {
                        Image(systemName: item.symbol)
                    }
                }.disabled(item.disabled)
            } else if item.quick {
                ControlGroup { MusicMenuItems(items: item.children) }
            } else if item.inline {
                Section { MusicMenuItems(items: item.children) }
            } else {
                Menu { MusicMenuItems(items: item.children) } label: { Label(item.title, systemImage: item.symbol) }
            }
        }
    }
}

private struct DeferredMusicMenuItems: View {
    let load: @MainActor @Sendable () async -> [MusicMenuItem]
    @State private var items: [MusicMenuItem] = []
    var body: some View {
        MusicMenuItems(items: items).task { items = await load() }
    }
}

struct MusicMenuButton: View {
    var title = "更多操作"
    /// Set for toolbar placement. On macOS a borderless, fixed-size menu inside a toolbar gets a narrow,
    /// full-height glass capsule; the default menu style with a Label lets the toolbar draw a round button.
    var usesToolbarStyle = false
    var onPresentationChange: (Bool) -> Void = { _ in }
    let items: () -> [MusicMenuItem]
    var body: some View {
#if os(iOS)
        IOSPlayerMenuButton(symbol: "ellipsis", accessibilityTitle: title,
                            onPresentationChange: onPresentationChange) { UIMenu(children: items().map(\.uiElement)) }
            .frame(width: 44, height: 44)
#else
        if usesToolbarStyle {
            Menu { MusicMenuItems(items: items()) } label: {
                Label(title, systemImage: "ellipsis")
            }
            .tint(.primary)
            .menuIndicator(.hidden)
            .help(title)
        } else {
            Menu { MusicMenuItems(items: items()) } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(.rect)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
#endif
    }
}
