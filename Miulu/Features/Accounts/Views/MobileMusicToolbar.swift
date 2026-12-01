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
private enum MobileMusicAccountDestination: Identifiable, Equatable {
    case login(CatalogSource)
    case profile(CatalogSource)
    case appleMusic
    case settings

    var id: String {
        switch self {
        case .login(let source): "login-\(source.rawValue)"
        case .profile(let source): "profile-\(source.rawValue)"
        case .appleMusic: "apple-music"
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
    @State private var appleMusicAccess = AppleMusicAccess.shared
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(MusicExperimentStore.self) private var experiments
    @Environment(\.scenePhase) private var scenePhase

    private var activeAccountSources: [CatalogSource] {
        MusicAccountMenuSources.visible(appleMusicEnabled: experiments.appleMusicEnabled).filter { source in
            source == .appleMusic ? appleMusicAccess.isAuthorized : accounts.account(for: source) != nil
        }
    }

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
                if activeAccountSources.isEmpty {
                    accountButton()
                }
                ForEach(activeAccountSources) { source in
                    accountButton(source: source)
                }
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
            case .appleMusic: AppleMusicAccountPopover()
            case .settings: MobileSettingsView()
            }
        }
        .onChange(of: experiments.appleMusicEnabled) { _, enabled in
            if !enabled, destination == .appleMusic { destination = nil }
            if !enabled, pendingDestination == .appleMusic { pendingDestination = nil }
        }
        .task(id: scenePhase) {
            if scenePhase == .active, experiments.appleMusicEnabled { await appleMusicAccess.refresh() }
        }
        .task(id: experiments.appleMusicEnabled) {
            if experiments.appleMusicEnabled { await appleMusicAccess.refresh() }
        }
    }

    private func accountButton(source: CatalogSource? = nil) -> some View {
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
    let source: CatalogSource?
    let onSelect: (MobileMusicAccountDestination) -> Void
    let onPopoverDismiss: () -> Void
    @Environment(MusicAccountStore.self) private var accounts
    @State private var appleMusicAccess = AppleMusicAccess.shared
    @State private var isShowingAccounts = false

    private var isLoggedIn: Bool {
        guard let source else { return false }
        return source == .appleMusic ? appleMusicAccess.isAuthorized : accounts.account(for: source) != nil
    }

    var body: some View {
        Button {
            isShowingAccounts = true
        } label: {
            Group {
                if let source {
                    MusicSourceLogo(source: source, isLoggedIn: isLoggedIn)
                } else {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: 23))
                        .foregroundStyle(.secondary)
                }
            }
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
        .accessibilityLabel(source?.displayName ?? "音乐账号")
        .accessibilityValue(source == .appleMusic ? appleMusicAccess.compactStatusText : (isLoggedIn ? "已登录" : "未登录"))
        .accessibilityHint("查看音乐账号和设置")
        .accessibilityIdentifier(source.map { "music-account-\($0.rawValue)" } ?? "music-accounts")
    }
}

private struct MobileMusicAccountsPopover: View {
    let onSelect: (MobileMusicAccountDestination) -> Void
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.appTheme) private var appTheme

    var body: some View {
        MusicAccountsPopover(
            onLogin: { onSelect($0 == .appleMusic ? .appleMusic : .login($0)) },
            onAccount: { onSelect($0 == .appleMusic ? .appleMusic : .profile($0)) },
            onSettings: { onSelect(.settings) }
        )
        .preferredColorScheme(appTheme == .northern ? .dark : nil)
        .task {
            await accounts.bootstrap()
        }
    }
}
#endif
