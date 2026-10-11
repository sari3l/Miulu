import SwiftUI

struct UnlockSettingsView: View {
    @Environment(UnlockChannelStore.self) private var channels
    @Environment(\.appTheme) private var appTheme

    var body: some View {
#if os(iOS)
        mobileForm
#else
        Form {
            Section {
                ForEach(channels.availableChannels) { channel in
                    channelRow(channel)
                }
            } header: {
                Text("备用音源")
            } footer: {
                Text("官方音源无法播放时，依次尝试已开启的备用渠道。")
            }

            Section {
                Toggle("自动检测渠道", isOn: Binding(
                    get: { channels.automaticChecks },
                    set: { channels.setAutomaticChecks($0) }
                ))
                .accessibilityIdentifier("unlock-auto-check")
                Button {
                    Task { await channels.checkNow() }
                } label: {
                    Label("立即检测", systemImage: "arrow.clockwise")
                }
                .disabled(channels.enabledChannels.isEmpty || !channels.checkingChannels.isEmpty)
                .accessibilityIdentifier("unlock-check-now")
            } footer: {
                Text("每 3 分钟检查一次。连接连续失败的渠道会暂时跳过，稍后重试。iOS 在后台暂停运行时停止检测，返回前台后补检。服务可访问并不代表每首歌都能播放。")
            }
        }
        .formStyle(.grouped)
#endif
    }

#if os(iOS)
    private var mobileForm: some View {
        Form {
            Section {
                ForEach(channels.availableChannels) { channel in
                    if channel == .youtube {
                        mobileChannelLabel(channel)
                    } else {
                        Toggle(isOn: Binding(
                            get: { channels.enabledChannels.contains(channel) },
                            set: { channels.setEnabled($0, for: channel) }
                        )) {
                            mobileChannelLabel(channel)
                        }
                        .tint(appTheme.tint)
                        .accessibilityIdentifier("unlock-channel-\(channel.rawValue)")
                    }
                }
            } header: {
                Text("播放音源")
            } footer: {
                Text("官方音源无法播放时，依次尝试已开启的备用音源。")
            }

            Section {
                Toggle("自动检测", isOn: Binding(
                    get: { channels.automaticChecks },
                    set: { channels.setAutomaticChecks($0) }
                ))
                .tint(appTheme.tint)
                .accessibilityIdentifier("unlock-auto-check")

                Button {
                    Task { await channels.checkNow() }
                } label: {
                    HStack {
                        Text(channels.checkingChannels.isEmpty ? "立即检测" : "正在检测…")
                        Spacer()
                        if !channels.checkingChannels.isEmpty { ProgressView() }
                    }
                }
                .disabled(channels.enabledChannels.isEmpty || !channels.checkingChannels.isEmpty)
                .accessibilityIdentifier("unlock-check-now")

                NavigationLink("检测详情") {
                    mobileDiagnostics
                        .navigationTitle("检测详情")
                        .navigationBarTitleDisplayMode(.inline)
                }
                .accessibilityIdentifier("unlock-diagnostics")
            } header: {
                Text("连接检测")
            } footer: {
                Text("每 3 分钟自动检测，回到前台时补检。连接状态不保证每首歌曲均可播放。")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(appTheme == .northern ? .hidden : .visible)
        .background(appTheme.background)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var mobileDiagnostics: some View {
        Form {
            ForEach(channels.availableChannels) { channel in
                let health = channels.health[channel] ?? UnlockChannelHealth()
                Section {
                    LabeledContent("连接状态", value: channels.enabledChannels.contains(channel) ? status(health) : "未开启")
                    if channels.checkingChannels.contains(channel) {
                        HStack {
                            Text("正在检测…")
                            Spacer()
                            ProgressView()
                        }
                    }
                    if let checkedAt = health.checkedAt {
                        LabeledContent("最近检测") {
                            Text(checkedAt, format: .dateTime.hour().minute().second())
                        }
                    }
                    if let verifiedAt = health.audioVerifiedAt {
                        LabeledContent("最近音频验证") {
                            Text(verifiedAt, format: .dateTime.hour().minute().second())
                        }
                    }
                    if let message = health.restriction ?? health.lastFailure {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(channel == .youtube ? "YouTube Music" : channel.displayName)
                } footer: {
                    if channel == .youtube {
                        Text("实验渠道可能受地区或登录验证限制，暂不支持无损音质。")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(appTheme == .northern ? .hidden : .visible)
        .background(appTheme.background)
    }

    private func channelSummary(_ channel: UnblockChannel) -> String {
        let prefix = channel == .youtube ? "实验渠道 · " : ""
        guard channels.enabledChannels.contains(channel) else { return prefix + "未开启" }
        if channels.checkingChannels.contains(channel) { return prefix + "正在检测…" }
        let health = channels.health[channel] ?? UnlockChannelHealth()
        if health.restriction != nil { return prefix + "播放受限" }
        if health.retryAfter != nil { return prefix + "暂不可用" }
        if health.audioConnectionFailure { return prefix + "音频连接异常" }
        if health.serviceReachable == false { return prefix + "连接异常" }
        if health.serviceReachable == true { return prefix + "可连接" }
        return prefix + "尚未检测"
    }

    private func mobileChannelLabel(_ channel: UnblockChannel) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(channel == .youtube ? "YouTube Music" : channel.displayName)
            Text(channelSummary(channel))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
#endif

    private func channelRow(_ channel: UnblockChannel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if channel == .youtube {
                Text("YouTube Music")
            } else {
                Toggle(channel.displayName, isOn: Binding(
                    get: { channels.enabledChannels.contains(channel) },
                    set: { channels.setEnabled($0, for: channel) }
                ))
                .accessibilityIdentifier("unlock-channel-\(channel.rawValue)")
            }

            if channels.enabledChannels.contains(channel) {
                let health = channels.health[channel] ?? UnlockChannelHealth()
                if channels.checkingChannels.contains(channel) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在检测…")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Label(status(health), systemImage: statusSymbol(health))
                        .font(.caption)
                        .foregroundStyle(health.lastFailure == nil ? Color.secondary : Color.orange)
                }
                if let message = health.restriction ?? health.lastFailure {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let checkedAt = health.checkedAt {
                    Text("最近检测：\(checkedAt, format: .dateTime.hour().minute().second())")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let verifiedAt = health.audioVerifiedAt {
                    Text("最近音频验证：\(verifiedAt, format: .dateTime.hour().minute().second())")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func status(_ health: UnlockChannelHealth) -> String {
        if health.restriction != nil { return "播放受限" }
        if health.retryAfter != nil { return "暂不可用，将重试" }
        if health.audioConnectionFailure { return "音频连接异常" }
        if health.serviceReachable == false { return "连接异常" }
        if health.serviceReachable == true {
            return health.audioVerifiedAt == nil ? "服务可访问 · 音频待验证" : "服务可访问"
        }
        return "尚未检测"
    }

    private func statusSymbol(_ health: UnlockChannelHealth) -> String {
        if health.lastFailure != nil { return "exclamationmark.circle" }
        return health.serviceReachable == true ? "network" : "questionmark.circle"
    }
}
