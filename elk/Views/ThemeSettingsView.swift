import SwiftUI

struct ThemeSettingsView: View {
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .northern
#if os(macOS)
    @AppStorage(DesktopLyricsPreference.storageKey) private var desktopLyricsEnabled = false
    let onDesktopLyricsPreferenceChange: @MainActor (Bool) -> Void

    init(
        onDesktopLyricsPreferenceChange: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.onDesktopLyricsPreferenceChange = onDesktopLyricsPreferenceChange
    }
#endif

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 14) {
                Image("ELKSymbolTemplate")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(
                        theme == .northern ? AppTheme.Palette.snow : theme.tint
                    )
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Elk 设置")
                        .font(.title2.weight(.semibold))
                    Text("调整外观与桌面歌词")
                        .foregroundStyle(.secondary)
                }
            }

            Text("主题")
                .font(.headline)

            VStack(spacing: 10) {
                ForEach(AppTheme.allCases) { option in
                    themeButton(option)
                }
            }

#if os(macOS)
            Divider()

            VStack(alignment: .leading, spacing: 9) {
                Toggle(isOn: $desktopLyricsEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("桌面歌词")
                            .font(.headline)
                        Text("在其他应用和全屏空间上方显示当前歌词")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityHint("开启或关闭置顶桌面歌词")

                Text("歌词浮层不会抢走当前应用焦点；拖动浮层可记住位置。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
            }
#endif

            Text("设置更改会立即应用。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(minWidth: 440, idealWidth: 480, maxWidth: 520, minHeight: 430)
#if os(macOS)
        .onChange(of: desktopLyricsEnabled, initial: true) { _, isEnabled in
            onDesktopLyricsPreferenceChange(isEnabled)
        }
#endif
    }

    private func themeButton(_ option: AppTheme) -> some View {
        Button {
            theme = option
        } label: {
            HStack(spacing: 14) {
                themePreview(option)

                VStack(alignment: .leading, spacing: 3) {
                    Text(option.name)
                        .font(.headline)
                    Text(option.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 12)

                Image(systemName: theme == option ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(theme == option ? option.tint : .secondary)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(
                theme == option ? option.tint.opacity(0.12) : Color.secondary.opacity(0.06),
                in: .rect(cornerRadius: 12)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        theme == option ? option.tint : Color.secondary.opacity(0.18),
                        lineWidth: theme == option ? 1.5 : 1
                    )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.name)主题")
        .accessibilityValue(theme == option ? "已选择" : "未选择")
        .accessibilityHint("切换到\(option.name)主题")
    }

    private func themePreview(_ option: AppTheme) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9)
                .fill(option == .northern ? AppTheme.Palette.charcoal : Color.secondary.opacity(0.12))

            HStack(spacing: 4) {
                Circle()
                    .fill(option == .northern ? AppTheme.Palette.snow : Color.primary)
                Circle()
                    .fill(option == .northern ? AppTheme.Palette.ice : Color.secondary)
                Circle()
                    .fill(option.tint)
            }
            .padding(9)
        }
        .frame(width: 64, height: 42)
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

#Preview {
    AppThemeContainer {
        ThemeSettingsView()
    }
}
