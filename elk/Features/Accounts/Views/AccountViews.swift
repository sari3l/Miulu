import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI

struct MusicAccountsPopover: View {
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.dismiss) private var dismiss

    private let sources: [CatalogSource] = [.netease, .qq]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("音乐账号")
                .font(.headline)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

            Divider()

            ForEach(Array(sources.enumerated()), id: \.element) { index, source in
                accountRow(for: source)

                if index < sources.count - 1 {
                    Divider()
                        .padding(.leading, 64)
                }
            }
        }
        .frame(width: 320)
    }

    @ViewBuilder
    private func accountRow(for source: CatalogSource) -> some View {
        let account = accounts.account(for: source)

        HStack(spacing: 12) {
            AccountAvatar(source: source, account: account)
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 3) {
                Text(source.displayName)
                    .font(.subheadline.weight(.semibold))

                Text(account.map { "\($0.nickname) · 已登录" } ?? "未登录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if account == nil {
                Button("登录") {
                    accounts.requestLogin(for: source)
                    dismiss()
                }
                .accessibilityLabel("登录\(source.displayName)账号")
            } else {
                MusicAccountLogoutMenu(source: source)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

}

struct MusicAccountsSettingsView: View {
    @Environment(MusicAccountStore.self) private var accounts

    var body: some View {
#if os(macOS)
        accountRows
            .frame(minWidth: 390, idealWidth: 415, minHeight: 430)
#else
        ScrollView {
            accountRows
        }
#endif
    }

    private var accountRows: some View {
        VStack(spacing: 0) {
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
        .task { await accounts.synchronizeAccounts() }
    }
}

private struct MusicAccountSettingsRow: View {
    @Environment(MusicAccountStore.self) private var accounts
    @State private var isRefreshing = false
    @State private var isRestoring = false
    @State private var cloudMessage: String?
    @State private var isShowingLogin = false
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
        .sheet(isPresented: $isShowingLogin) {
            MusicLoginSheet(source: source)
        }
        .alert("账号操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var rowContent: some View {
        HStack(spacing: 14) {
            accountIdentity
            Spacer(minLength: 16)
            accountActions
        }
    }

    private var accountIdentity: some View {
        HStack(spacing: 14) {
            AccountAvatar(source: source, account: account)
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
                isShowingLogin = true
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
    @State private var cloudRestoreTask: Task<Void, Never>?
    @State private var isRestoringCloud = false
    @State private var cloudRestoreMessage: String?

    var body: some View {
        Group {
#if os(iOS)
            NavigationStack {
                loginContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
#else
            loginContent
#endif
        }
        .loginSheetSurface(for: appTheme)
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
                if let qrCodeImage {
                    Image(qrCodeImage, scale: 1, orientation: .up, label: Text("登录二维码"))
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(16)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                } else if errorMessage == nil {
                    ProgressView("正在获取二维码…")
                        .controlSize(.small)
                } else {
                    Image(systemName: "qrcode")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 200, height: 200)

            statusContent
                .frame(maxWidth: .infinity, minHeight: 24)

            Button {
                restoreFromICloud()
            } label: {
                Label(isRestoringCloud ? "正在恢复…" : "从 iCloud 恢复登录", systemImage: "icloud.and.arrow.down")
            }
            .font(.subheadline)
            .disabled(isRestoringCloud)

            if let cloudRestoreMessage {
                Text(cloudRestoreMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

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
        Button("刷新二维码") {
            startLogin()
        }
        .keyboardShortcut(.defaultAction)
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
        if let errorMessage {
            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
        } else {
            switch loginState {
            case .waiting:
                Label("等待扫码", systemImage: "viewfinder")
                    .foregroundStyle(.secondary)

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
                Label("二维码已过期，请刷新", systemImage: "clock.badge.exclamationmark")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var shouldOfferRefresh: Bool {
        if errorMessage != nil { return true }
        if case .expired = loginState { return true }
        return false
    }

    private func startLogin() {
        cancelLogin()
        loginState = .waiting
        qrCodeImage = nil
        errorMessage = nil
        let requestedMethod = loginMethod

        loginTask = Task { @MainActor in
            do {
                let newTicket = try await accounts.beginQRCodeLogin(
                    for: source,
                    method: requestedMethod
                )
                try Task.checkCancellation()

                guard let image = QRCodeRenderer.image(for: newTicket.qrCode) else {
                    throw MusicServiceError.requestFailed("无法读取登录二维码")
                }

                qrCodeImage = image

                var consecutivePollingErrors = 0
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(1_200))
                    let newState: MusicLoginState
                    do {
                        newState = try await accounts.pollQRCodeLogin(newTicket)
                        consecutivePollingErrors = 0
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let error as MusicServiceError {
                        guard case .transientNetwork = error else { throw error }
                        consecutivePollingErrors += 1
                        if consecutivePollingErrors >= 10 { throw error }
                        continue
                    }
                    try Task.checkCancellation()

                    loginState = newState
                    switch newState {
                    case .authenticated:
                        dismiss()
                        return
                    case .expired:
                        return
                    case .waiting, .scanned:
                        continue
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cancelLogin() {
        loginTask?.cancel()
        loginTask = nil
        cloudRestoreTask?.cancel()
        cloudRestoreTask = nil
        isRestoringCloud = false
        accounts.cancelQRCodeLogin(for: source)
    }

    private func restoreFromICloud() {
        cancelLogin()
        isRestoringCloud = true
        cloudRestoreMessage = nil
        cloudRestoreTask = Task { @MainActor in
            defer { isRestoringCloud = false }
            do {
                let restored = try await accounts.restoreFromICloud(for: source)
                try Task.checkCancellation()
                if restored {
                    dismiss()
                } else {
                    cloudRestoreMessage = "尚未找到有效登录信息。请确认另一台设备已登录并开启 iCloud 钥匙串，或继续扫码登录。"
                    startLogin()
                }
            } catch is CancellationError {
                if !Task.isCancelled { startLogin() }
                return
            } catch {
                guard !Task.isCancelled else { return }
                cloudRestoreMessage = "暂时无法恢复：\(error.localizedDescription)"
                startLogin()
            }
        }
    }

    private func cancelAndDismiss() {
        cancelLogin()
        dismiss()
    }
}

private extension View {
    @ViewBuilder
    func loginSheetSurface(for theme: AppTheme) -> some View {
        if theme == .northern {
            background(theme.background)
                .tint(theme.accentForeground)
                .presentationBackground(theme.background)
        } else {
            self
        }
    }
}

private struct AccountAvatar: View {
    let source: CatalogSource
    let account: MusicSourceAccount?

    var body: some View {
        Group {
            if let avatarURL = account?.avatarURL,
               let url = URL(string: avatarURL) {
                CachedRemoteImage(url: url, targetSize: 36) {
                    fallback
                }
            } else {
                fallback
            }
        }
        .clipShape(Circle())
    }

    private var fallback: some View {
        ZStack {
            Circle()
                .fill(source.accountTint.opacity(0.14))
            Image(systemName: source.accountSystemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(source.accountTint)
        }
    }
}

private enum QRCodeRenderer {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func image(for payload: MusicQRCodePayload) -> CGImage? {
        switch payload {
        case .text(let value):
            return textQRCode(value)
        case .imageData(let data):
            return decodedImage(data)
        }
    }

    private static func textQRCode(_ value: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "M"

        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        return context.createCGImage(scaled, from: scaled.extent)
    }

    private static func decodedImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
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

    var accountSystemImage: String {
        switch self {
        case .netease: "waveform.circle.fill"
        case .qq: "music.note.tv.fill"
        case .joox: "music.note.list"
        case .mock: "music.note.house.fill"
        case .spotify: "dot.radiowaves.left.and.right"
        default: "music.note"
        }
    }

    var accountTint: Color {
        switch self {
        case .netease: .red
        case .qq: .green
        case .joox: .orange
        case .mock: .secondary
        case .spotify: .green
        default: .secondary
        }
    }
}
