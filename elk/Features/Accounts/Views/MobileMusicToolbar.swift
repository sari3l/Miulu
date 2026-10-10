import SwiftUI

extension View {
    @ViewBuilder
    func mobileMusicToolbar() -> some View {
#if os(iOS)
        modifier(MobileMusicToolbarModifier())
#else
        self
#endif
    }
}

#if os(iOS)
private enum MobileMusicAccountDestination: Identifiable {
    case login(CatalogSource)
    case profile(CatalogSource)
    case settings

    var id: String {
        switch self {
        case .login(let source): "login-\(source.rawValue)"
        case .profile(let source): "profile-\(source.rawValue)"
        case .settings: "settings"
        }
    }
}

private struct MobileMusicToolbarModifier: ViewModifier {
    @State private var destination: MobileMusicAccountDestination?
    @State private var pendingDestination: MobileMusicAccountDestination?

    func body(content: Content) -> some View {
        content
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    accountButton(source: .qq)
                    accountButton(source: .netease)
                }
            }
            .musicAccountPresentation(item: $destination) { destination in
                switch destination {
                case .login(let source): MusicLoginSheet(source: source)
                case .profile(let source): MusicAccountDetailSheet(source: source)
                case .settings: MobileSettingsView()
                }
            }
    }

    private func accountButton(source: CatalogSource) -> some View {
        MobileMusicAccountButton(
            source: source,
            onSelect: { pendingDestination = $0 },
            onPopoverDismiss: {
                guard let pendingDestination else { return }
                destination = pendingDestination
                self.pendingDestination = nil
            }
        )
    }
}

private struct MobileMusicAccountButton: View {
    let source: CatalogSource
    let onSelect: (MobileMusicAccountDestination) -> Void
    let onPopoverDismiss: () -> Void
    @Environment(MusicAccountStore.self) private var accounts
    @State private var isShowingAccounts = false

    private var isLoggedIn: Bool { accounts.account(for: source) != nil }

    var body: some View {
        Button {
            isShowingAccounts = true
        } label: {
            MusicSourceLogo(source: source, isLoggedIn: isLoggedIn)
                .frame(width: 23, height: 23)
                .frame(minWidth: 32, minHeight: 32)
        }
        .popover(isPresented: $isShowingAccounts, arrowEdge: .top) {
            MobileMusicAccountsPopover { destination in
                // Close the menu immediately rather than serializing two modal animations.
                onSelect(destination)
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { isShowingAccounts = false }
            }
                .presentationCompactAdaptation(.popover)
                .onDisappear(perform: onPopoverDismiss)
        }
        .accessibilityLabel(source.displayName)
        .accessibilityValue(isLoggedIn ? "已登录" : "未登录")
        .accessibilityHint("查看音乐账号和设置")
        .accessibilityIdentifier("music-account-\(source.rawValue)")
    }
}

private struct MobileMusicAccountsPopover: View {
    let onSelect: (MobileMusicAccountDestination) -> Void
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.appTheme) private var appTheme

    var body: some View {
        MusicAccountsPopover(
            onLogin: { onSelect(.login($0)) },
            onAccount: { onSelect(.profile($0)) },
            onSettings: { onSelect(.settings) }
        )
        .preferredColorScheme(appTheme == .northern ? .dark : nil)
        .task {
            await accounts.bootstrap()
        }
    }
}
#endif
