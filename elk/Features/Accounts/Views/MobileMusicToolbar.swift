import SwiftUI

extension View {
    @ViewBuilder
    func mobileMusicPage(showsSearch: Bool = false) -> some View {
#if os(iOS)
        toolbar(showsSearch ? .visible : .hidden, for: .navigationBar)
            .toolbarTitleDisplayMode(.inline)
            .toolbar(removing: showsSearch ? .title : nil)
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

/// Lives inside the page's scroll content so the title and accounts leave
/// together, without changing navigation-bar geometry during a scroll.
struct MobileMusicPageHeader: View {
    let title: String
    var onCreatePlaylist: (() -> Void)? = nil
    @State private var destination: MobileMusicAccountDestination?
    @State private var pendingDestination: MobileMusicAccountDestination?

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Text(title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onCreatePlaylist {
                Button("新建播放列表", systemImage: "plus", action: onCreatePlaylist)
                    .labelStyle(.iconOnly)
                    .font(.system(size: 20, weight: .regular))
                    .frame(width: 44, height: 44)
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityIdentifier("library-create-playlist")
            }
            HStack(spacing: 8) {
                accountButton(source: .qq)
                accountButton(source: .netease)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.vertical, 8)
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
                .frame(width: 44, height: 44)
                .contentShape(.rect)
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
