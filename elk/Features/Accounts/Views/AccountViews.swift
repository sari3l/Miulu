import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI

struct MusicAccountsPopover: View {
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @State private var loggingOutSources: Set<CatalogSource> = []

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
            } else if loggingOutSources.contains(source) {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 44)
                    .accessibilityLabel("正在退出\(source.displayName)账号")
            } else {
                Button("退出") {
                    logout(source)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("退出\(source.displayName)账号")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func logout(_ source: CatalogSource) {
        guard loggingOutSources.insert(source).inserted else { return }

        Task {
            await accounts.logout(source)
            loggingOutSources.remove(source)
        }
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

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 30)
    }
}

private struct MusicAccountSettingsRow: View {
    @Environment(MusicAccountStore.self) private var accounts
    @State private var isRefreshing = false
    @State private var isLoggingOut = false
    @State private var isShowingLogin = false
    @State private var errorMessage = ""
    @State private var isShowingError = false

    let source: CatalogSource

    private var account: MusicSourceAccount? {
        accounts.account(for: source)
    }

    private var isBusy: Bool {
        isRefreshing || isLoggingOut
    }

    var body: some View {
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
            Button("登录") {
                isShowingLogin = true
            }
            .accessibilityLabel("登录\(source.displayName)账号")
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

            Button("退出", role: .destructive) {
                logout()
            }
            .disabled(isBusy)
            .accessibilityLabel("退出\(source.displayName)账号")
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

    private func logout() {
        guard !isBusy else { return }
        isLoggingOut = true

        Task { @MainActor in
            await accounts.logout(source)
            isLoggingOut = false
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

    var body: some View {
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

            HStack {
                Button("取消", role: .cancel) {
                    cancelAndDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                if shouldOfferRefresh {
                    Button("刷新二维码") {
                        startLogin()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 320)
        .loginSheetSurface(for: appTheme)
        .onAppear(perform: startLogin)
        .onChange(of: selectedLoginMethod) { _, _ in
            startLogin()
        }
        .onDisappear(perform: cancelLogin)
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
