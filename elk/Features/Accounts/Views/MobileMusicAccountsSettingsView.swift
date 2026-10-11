#if os(iOS)
import SwiftUI

struct MobileMusicAccountsSettingsView: View {
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(MusicExperimentStore.self) private var experiments
    @Environment(\.appTheme) private var appTheme
    @State private var loginSource: CatalogSource?

    var body: some View {
        Form {
            if experiments.appleMusicEnabled {
                Section { AppleMusicSettingsSection() }
            }
            ForEach(accounts.supportedSources) { source in
                MobileMusicAccountSettingsSection(source: source) {
                    loginSource = source
                }
            }

            Section {
                Button {
                    Task { await accounts.synchronizeAccounts() }
                } label: {
                    HStack {
                        Text("检查登录同步")
                        Spacer()
                        if accounts.isSynchronizing {
                            ProgressView()
                        }
                    }
                }
                .disabled(accounts.isSynchronizing)
                .accessibilityIdentifier("music-settings-sync")
            } header: {
                Text("iCloud")
            } footer: {
                Text("使用同一 Apple 账户并开启“密码与钥匙串”，可在设备间自动同步登录。")
                if !accounts.synchronizationErrors.isEmpty {
                    Text("登录同步暂不可用，可稍后重试或扫码登录。")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(appTheme == .northern ? .hidden : .visible)
        .background(appTheme.background)
        .navigationBarTitleDisplayMode(.inline)
        .musicAccountPresentation(item: $loginSource) { source in
            MusicLoginSheet(source: source)
        }
    }
}

private struct MobileMusicAccountSettingsSection: View {
    let source: CatalogSource
    let onLogin: () -> Void

    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var account: MusicSourceAccount? { accounts.account(for: source) }

    var body: some View {
        Section {
            if let account {
                accountIdentity
                LabeledContent("用户 ID", value: account.userID)
                    .textSelection(.enabled)
            } else {
                Button(action: onLogin) {
                    accountIdentity
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("music-settings-account-\(source.rawValue)")

                Button {
                    performAccountOperation()
                } label: {
                    HStack {
                        Text("从 iCloud 恢复登录")
                        Spacer()
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking)
                .accessibilityIdentifier("music-settings-refresh-\(source.rawValue)")
            }

            if account != nil {
                MusicAccountLogoutMenu(source: source)
                    .tint(.red)
                    .foregroundStyle(.red)
            }
        }
        .alert("账号操作未完成", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var accountIdentity: some View {
        HStack(spacing: 12) {
            AccountAvatar(source: source, account: account, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(source.displayName)
                    .foregroundStyle(.primary)
                Text(account?.nickname ?? "未登录，点击登录")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("music-settings-account-\(source.rawValue)")
            Spacer()
            if account != nil {
                Button(action: performAccountOperation) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .symbolEffect(
                            .rotate.wholeSymbol,
                            options: .repeating,
                            isActive: isWorking && !reduceMotion
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .disabled(isWorking)
                .accessibilityLabel("同步\(source.displayName)账号资料")
                .accessibilityValue(isWorking ? "正在同步" : "")
                .accessibilityIdentifier("music-settings-refresh-\(source.rawValue)")
            } else {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }

    private func performAccountOperation() {
        guard !isWorking else { return }
        let isRestoring = account == nil
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do {
                if isRestoring {
                    if try await !accounts.restoreFromICloud(for: source) {
                        errorMessage = "尚未找到有效登录信息，可稍后重试或扫码登录。"
                    }
                } else {
                    try await accounts.refreshAccount(for: source)
                }
            } catch is CancellationError {
                return
            } catch {
                errorMessage = "暂时无法\(isRestoring ? "恢复登录" : "更新账号资料")，请稍后重试。"
            }
        }
    }
}
#endif
