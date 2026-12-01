import SwiftUI

struct MusicAccountsPopover: View {
    var onLogin: ((CatalogSource) -> Void)? = nil
    var onAccount: ((CatalogSource) -> Void)? = nil
    var onSettings: (() -> Void)? = nil
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(MusicExperimentStore.self) private var experiments
    @Environment(\.dismiss) private var dismiss

    private var sources: [CatalogSource] {
        MusicAccountMenuSources.visible(appleMusicEnabled: experiments.appleMusicEnabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sources) { source in
                accountRow(for: source)

                if source != sources.last {
                    Divider()
                        .padding(.leading, 60)
                }
            }

            if let onSettings {
                Rectangle()
                    .fill(.primary.opacity(0.22))
                    .frame(height: 1)
                    .accessibilityHidden(true)
                Button(action: onSettings) {
                    HStack(spacing: 12) {
                        Image(systemName: "gearshape").frame(width: 36)
                        Text("设置")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MusicAccountPopoverButtonStyle())
                .accessibilityIdentifier("music-accounts-settings")
            }
        }
        .frame(width: 250)
    }

    @ViewBuilder
    private func accountRow(for source: CatalogSource) -> some View {
        if source == .appleMusic {
            AppleMusicAccountRow(onSelect: onAccount.map { select in { select(.appleMusic) } })
        } else {
            standardAccountRow(for: source)
        }
    }

    @ViewBuilder
    private func standardAccountRow(for source: CatalogSource) -> some View {
        let account = accounts.account(for: source)

        if account == nil {
            Button {
                if let onLogin {
                    onLogin(source)
                } else {
                    dismiss()
                    accounts.requestLogin(for: source)
                }
            } label: {
                accountIdentity(for: source, account: nil)
            }
            .buttonStyle(MusicAccountPopoverButtonStyle())
            .disabled(accounts.isBootstrapping)
            .accessibilityLabel("\(source.displayName)，\(accounts.isBootstrapping ? "正在检测登录状态" : "未登录，点击登录")")
            .accessibilityIdentifier("music-accounts-login-\(source.rawValue)")
        } else if let onAccount {
            Button {
                onAccount(source)
            } label: {
                accountIdentity(for: source, account: account)
            }
            .buttonStyle(MusicAccountPopoverButtonStyle())
            .accessibilityHint("查看用户信息")
            .accessibilityIdentifier("music-accounts-profile-\(source.rawValue)")
        } else {
            accountIdentity(for: source, account: account)
        }
    }

    private func accountIdentity(for source: CatalogSource, account: MusicSourceAccount?) -> some View {
        HStack(spacing: 12) {
            MusicSourceLogo(source: source, isLoggedIn: account != nil)
                .frame(width: 28, height: 28)
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 3) {
                Text(source.displayName)
                    .font(.subheadline.weight(.semibold))

                Text(account.map { "\($0.nickname) · 已登录" }
                     ?? (accounts.isBootstrapping ? "正在检测登录状态…" : "未登录，点击登录"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if account == nil || onAccount != nil {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            } else {
                MusicAccountLogoutMenu(source: source)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

}

private struct MusicAccountPopoverButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.08 : 0))
    }
}

struct MusicAccountsSettingsView: View {
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(MusicExperimentStore.self) private var experiments

    var body: some View {
#if os(macOS)
        accountRows
            .frame(minWidth: 390, idealWidth: 415, minHeight: 430)
#else
        MobileMusicAccountsSettingsView()
#endif
    }

    private var accountRows: some View {
        ScrollView {
            VStack(spacing: 0) {
                if experiments.appleMusicEnabled {
                    AppleMusicSettingsSection()
                    Divider()
                }
                ForEach(accounts.supportedSources) { source in
                    MusicAccountSettingsRow(source: source)
                    Divider()
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("在任一设备扫码登录后，可通过 iCloud 钥匙串恢复到其他设备。请使用同一 Apple 账户，并开启“密码与钥匙串”同步。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("检查登录同步", systemImage: "arrow.clockwise.icloud") {
                        Task { await accounts.synchronizeAccounts() }
                    }
                    .disabled(accounts.isSynchronizing)
                    ForEach(accounts.supportedSources) { source in
                        if let message = accounts.synchronizationErrors[source] {
                            Text("\(source.displayName)登录同步暂不可用：\(message)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 20)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.top, 30)
        }
        .task { await accounts.synchronizeAccounts() }
    }
}

private struct MusicAccountSettingsRow: View {
    @Environment(MusicAccountStore.self) private var accounts
    @State private var isRefreshing = false
    @State private var isRestoring = false
    @State private var cloudMessage: String?
    @State private var loginSource: CatalogSource?
    @State private var errorMessage = ""
    @State private var isShowingError = false

    let source: CatalogSource

    private var account: MusicSourceAccount? {
        accounts.account(for: source)
    }

    private var isBusy: Bool {
        isRefreshing || isRestoring
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
#if os(macOS)
                rowContent
#else
                VStack(alignment: .leading, spacing: 12) {
                    accountIdentity
                    HStack(spacing: 20) {
                        accountActions
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
#endif
            }
            if let cloudMessage {
                Text(cloudMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 14)
        .musicAccountPresentation(item: $loginSource) { source in
            MusicLoginSheet(source: source)
        }
        .alert("账号操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var rowContent: some View {
        MusicAccountSettingsRowLayout(
            title: source.displayName,
            subtitle: account?.nickname ?? "未登录"
        ) {
            AccountAvatar(source: source, account: account, size: 42)
        } actions: {
            accountActions
        }
    }

    private var accountIdentity: some View {
        HStack(spacing: 14) {
            AccountAvatar(source: source, account: account, size: 42)
                .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text(source.displayName)
                    .font(.headline)

                Text(account?.nickname ?? "未登录")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var accountActions: some View {
        if account == nil {
            Button("扫码登录") {
                loginSource = source
            }
            .accessibilityLabel("登录\(source.displayName)账号")
            Button(isRestoring ? "正在恢复…" : "从 iCloud 恢复") {
                restoreFromICloud()
            }
            .disabled(isBusy)
        } else {
            Button {
                refreshAccount()
            } label: {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text("更新资料")
                }
            }
            .frame(minWidth: 64)
            .disabled(isBusy)
            .accessibilityLabel(
                isRefreshing
                    ? "正在更新\(source.displayName)账号资料"
                    : "更新\(source.displayName)账号资料"
            )

            MusicAccountLogoutMenu(source: source)
            .disabled(isBusy)
        }
    }

    private func refreshAccount() {
        guard !isBusy else { return }
        isRefreshing = true

        Task { @MainActor in
            defer { isRefreshing = false }
            do {
                try await accounts.refreshAccount(for: source)
            } catch is CancellationError {
                return
            } catch {
                presentError(error)
            }
        }
    }

    private func restoreFromICloud() {
        guard !isBusy else { return }
        isRestoring = true
        cloudMessage = nil
        Task { @MainActor in
            defer { isRestoring = false }
            do {
                if try await !accounts.restoreFromICloud(for: source) {
                    cloudMessage = "尚未找到有效登录信息，可稍后重试或扫码登录。"
                }
            } catch is CancellationError {
                return
            } catch { presentError(error) }
        }
    }

    private func presentError(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

#if os(iOS)
struct MusicAccountDetailSheet: View {
    let source: CatalogSource

    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var appTheme
    @Environment(\.systemAppColorScheme) private var systemColorScheme
    @State private var isLoggingOut = false
    @State private var logoutError: String?

    private var account: MusicSourceAccount? { accounts.account(for: source) }

    private var secondaryForeground: Color {
        appTheme == .northern ? AppTheme.Palette.ice : .secondary
    }

    var body: some View {
        accountContent
            .fixedMusicAccountSheet(height: 400)
            .onChange(of: account?.id, initial: true) { _, accountID in
                if accountID == nil { dismiss() }
            }
    }

    private var accountContent: some View {
        NavigationStack {
            ScrollView {
                if let account {
                    VStack(spacing: 12) {
                        AccountAvatar(source: source, account: account, size: 72)

                        Text(account.nickname)
                            .font(.title2.weight(.semibold))
                            .multilineTextAlignment(.center)

                        Text("用户 ID：\(account.userID)")
                            .font(.footnote)
                            .foregroundStyle(secondaryForeground)
                            .textSelection(.enabled)

                        Text("已登录")
                            .font(.caption)
                            .foregroundStyle(secondaryForeground)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                }
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 10) {
                    if let logoutError {
                        Text(logoutError)
                            .font(.footnote)
                            .foregroundStyle(secondaryForeground)
                            .multilineTextAlignment(.center)
                    }

                    Button(role: .destructive, action: logout) {
                        Text(isLoggingOut ? "正在退出…" : "退出登录")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.Palette.destructive)
                    .controlSize(.large)
                    .disabled(isLoggingOut || account == nil)
                    .accessibilityIdentifier("music-account-profile-logout")
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
            .background(appTheme.background)
            .navigationTitle(source.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .disabled(isLoggingOut)
                        .accessibilityIdentifier("music-account-profile-close")
                }
            }
        }
        .preferredColorScheme(appTheme == .northern ? .dark : systemColorScheme)
        .tint(appTheme.accentForeground)
    }

    private func logout() {
        guard !isLoggingOut, account != nil else { return }
        isLoggingOut = true
        logoutError = nil
        Task { @MainActor in
            defer { isLoggingOut = false }
            do {
                try await accounts.logout(source, scope: .thisDevice)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                logoutError = "暂时无法退出，请稍后重试。"
            }
        }
    }
}
#endif

struct MusicLoginSheet: View {
    let source: CatalogSource

    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var appTheme
    @State private var selectedLoginMethod: MusicLoginMethod = .wechat
    @State private var loginState: MusicLoginState = .waiting
    @State private var qrCodeImage: CGImage?
    @State private var errorMessage: String?
    @State private var loginTask: Task<Void, Never>?
    @State private var isCheckingAccount = true

    var body: some View {
        Group {
#if os(iOS)
            NavigationStack {
                ScrollView {
                    loginContent.frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.top, for: .alignment)
                .scrollBounceBehavior(.basedOnSize)
                .background(appTheme.background)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭", systemImage: "xmark") {
                            cancelAndDismiss()
                        }
                        .labelStyle(.iconOnly)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("music-login-close")
                    }
                }
            }
            .fixedMusicAccountSheet(height: 500)
#else
            loginContent
                .accountSheetSurface(for: appTheme)
#endif
        }
        .onAppear(perform: startLogin)
        .onChange(of: selectedLoginMethod) { _, _ in
            startLogin()
        }
        .onDisappear(perform: cancelLogin)
    }

    private var loginContent: some View {
        VStack(spacing: 14) {
            header

            if source == .qq {
                Picker("扫码方式", selection: $selectedLoginMethod) {
                    Text("微信").tag(MusicLoginMethod.wechat)
                    Text("QQ").tag(MusicLoginMethod.qq)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                .accessibilityLabel("QQ 音乐扫码方式")
            }

            Group {
                if let errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.system(size: 32, weight: .regular))
                            .foregroundStyle(.secondary)
                        Text("暂时无法登录").font(.headline)
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, minHeight: 200)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 18))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("music-login-error")
                } else if let qrCodeImage {
                    Image(qrCodeImage, scale: 1, orientation: .up, label: Text("登录二维码"))
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(16)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                        .frame(width: 200, height: 200)
                } else {
                    ProgressView(isCheckingAccount ? "正在检查登录状态…" : "正在获取二维码…")
                        .controlSize(.small)
                        .frame(width: 200, height: 200)
                }
            }

            statusContent
                .frame(maxWidth: .infinity, minHeight: 24)

#if os(iOS)
            if shouldOfferRefresh {
                refreshButton
            }
#else
            HStack {
                Button("取消", role: .cancel) {
                    cancelAndDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                if shouldOfferRefresh {
                    refreshButton
                }
            }
#endif
        }
        .padding(20)
        .frame(width: 320)
    }

    private var refreshButton: some View {
        Button("重试") {
            startLogin()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("music-login-retry")
    }

    private var header: some View {
        VStack(spacing: 5) {
            Text("登录\(source.displayName)")
                .font(.headline)

            Text(source.loginInstruction(for: loginMethod))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var loginMethod: MusicLoginMethod {
        source == .qq ? selectedLoginMethod : .serviceApp
    }

    @ViewBuilder
    private var statusContent: some View {
        if errorMessage == nil && !isCheckingAccount {
            switch loginState {
            case .waiting:
                if qrCodeImage != nil {
                    Label("等待扫码", systemImage: "viewfinder")
                        .foregroundStyle(.secondary)
                }

            case .scanned(let nickname):
                VStack(spacing: 5) {
                    Label("已扫码，请在手机上确认", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    if let nickname, !nickname.isEmpty {
                        Text(nickname)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

            case .authenticated:
                Label("登录成功", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)

            case .expired:
                Label("二维码已过期，正在自动刷新…", systemImage: "arrow.clockwise")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var shouldOfferRefresh: Bool {
        errorMessage != nil
    }

    private func startLogin() {
        cancelLogin()
        loginState = .waiting
        qrCodeImage = nil
        errorMessage = nil
        isCheckingAccount = true
        let requestedMethod = loginMethod

        loginTask = Task { @MainActor in
            do {
                if try await accounts.prepareForLogin(for: source) != nil {
                    dismiss()
                    return
                }
                isCheckingAccount = false
                try await MusicQRCodeLoginFlow.authenticate(
                    begin: { try await accounts.beginQRCodeLogin(for: source, method: requestedMethod) },
                    poll: { try await accounts.pollQRCodeLogin($0) },
                    showTicket: { ticket in
                        qrCodeImage = nil
                        guard let ticket else { return }
                        let rendered = await QRCodeRenderer.shared.image(for: ticket.qrCode)
                        try Task.checkCancellation()
                        guard let rendered else { throw MusicServiceError.invalidResponse }
                        qrCodeImage = rendered.image
                    },
                    showState: { loginState = $0 }
                )
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                accounts.cancelQRCodeLogin(for: source)
                qrCodeImage = nil
                isCheckingAccount = false
                errorMessage = MusicLoginErrorPresentation.message(for: error)
            }
        }
    }

    private func cancelLogin() {
        loginTask?.cancel()
        loginTask = nil
        accounts.cancelQRCodeLogin(for: source)
    }

    private func cancelAndDismiss() {
        cancelLogin()
        dismiss()
    }
}

private extension View {
    @ViewBuilder
    func accountSheetSurface(for theme: AppTheme) -> some View {
        if theme == .northern {
            background(theme.background)
                .preferredColorScheme(.dark)
                .tint(theme.accentForeground)
                .presentationBackground(theme.background)
        } else {
            self
        }
    }
}

struct AccountAvatar: View {
    let source: CatalogSource
    let account: MusicSourceAccount?
    var size: CGFloat = 36

    var body: some View {
        Group {
            if let avatarURL = account?.avatarURL,
               let url = URL(string: avatarURL) {
                CachedRemoteImage(url: url, targetSize: size) {
                    fallback
                }
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var fallback: some View {
        ZStack {
            Circle()
                .fill(Color.secondary.opacity(0.12))
            MusicSourceLogo(source: source, isLoggedIn: account != nil)
                .padding(size * 0.24)
        }
    }
}

private extension CatalogSource {
    func loginInstruction(for method: MusicLoginMethod) -> String {
        switch (self, method) {
        case (.netease, _):
            "请使用网易云音乐 App 扫描二维码"
        case (.qq, .wechat):
            "请使用微信扫描二维码并确认"
        case (.qq, .qq):
            "请使用手机 QQ 扫描二维码并确认"
        case (.qq, .serviceApp):
            "请扫描二维码并确认"
        default:
            "请使用\(displayName)扫描二维码并确认"
        }
    }

}
