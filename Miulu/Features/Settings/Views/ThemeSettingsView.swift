import SwiftUI

struct ThemeSettingsView: View {
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .northern
#if os(macOS)
    @AppStorage(DesktopLyricsPreference.storageKey) private var desktopLyricsEnabled = false
    @AppStorage(DesktopLyricsPreference.lineModeStorageKey)
    private var desktopLyricsLineMode: DesktopLyricsLineMode = .single
    @AppStorage(DesktopLyricsPreference.twoLineAlignmentStorageKey)
    private var desktopLyricsTwoLineAlignment: DesktopLyricsTwoLineAlignment = .split
    @AppStorage(DesktopLyricsPreference.backgroundOpacityStorageKey)
    private var desktopLyricsBackgroundOpacity = DesktopLyricsPreference.defaultBackgroundOpacity
    let onDesktopLyricsPreferenceChange: @MainActor (Bool) -> Void

    init(
        onDesktopLyricsPreferenceChange: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.onDesktopLyricsPreferenceChange = onDesktopLyricsPreferenceChange
    }
#endif

    var body: some View {
#if os(iOS)
        Form {
            Section {
                ForEach(AppTheme.allCases) { option in
                    Button {
                        theme = option
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(option.name)
                                    .foregroundStyle(.primary)
                                Text(option.detail)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 12)
                            if theme == option {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(option.name)主题")
                    .accessibilityValue(theme == option ? "已选择" : "未选择")
                    .accessibilityIdentifier("settings-theme-\(option.rawValue)")
                }
            } header: {
                Text("外观")
            } footer: {
                Text("主题更改会立即应用。")
            }

            Section {
                LabeledContent("无法播放时自动跳过", value: "已开启")
            } header: {
                Text("播放")
            } footer: {
                Text("所有音源均无法播放时，自动尝试下一首；没有待播歌曲时停止。")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(theme == .northern ? .hidden : .visible)
        .background(theme.background)
        .navigationBarTitleDisplayMode(.inline)
#else
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("主题")
                    .font(.headline)

                VStack(spacing: 10) {
                    ForEach(AppTheme.allCases) { option in
                        themeButton(option)
                    }
                }

                Divider()

                Text("播放")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 3) {
                    Text("无法播放时自动跳过")
                        .font(.headline)
                    Text("所有音源均无法播放时，自动尝试下一首待播歌曲；没有待播歌曲时停止。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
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

                    Divider()

                    Picker("歌词行数", selection: $desktopLyricsLineMode) {
                        ForEach(DesktopLyricsLineMode.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!desktopLyricsEnabled)
                    .accessibilityLabel("桌面歌词行数")
                    .accessibilityValue(desktopLyricsLineMode.label)

                    Picker("双行对齐", selection: $desktopLyricsTwoLineAlignment) {
                        ForEach(DesktopLyricsTwoLineAlignment.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!desktopLyricsEnabled || desktopLyricsLineMode == .single)
                    .accessibilityLabel("桌面歌词双行对齐方式")
                    .accessibilityValue(desktopLyricsTwoLineAlignment.label)

                    VStack(spacing: 5) {
                        HStack {
                            Text("背景不透明度")
                            Spacer()
                            Text("\(desktopLyricsBackgroundOpacityPercentage)%")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }

                        Slider(
                            value: desktopLyricsBackgroundOpacityBinding,
                            in: DesktopLyricsPreference.backgroundOpacityRange,
                            step: 0.01
                        )
                        .accessibilityLabel("桌面歌词背景不透明度")
                        .accessibilityValue("\(desktopLyricsBackgroundOpacityPercentage)%")
                        .accessibilityHint("数值越低，桌面歌词背景越透明")
                    }
                    .disabled(!desktopLyricsEnabled)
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
            .padding(.horizontal, 24)
            .padding(.top, 30)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
#if os(macOS)
        .frame(minWidth: 390, idealWidth: 415, minHeight: 430)
        .onChange(of: desktopLyricsEnabled, initial: true) { _, isEnabled in
            onDesktopLyricsPreferenceChange(isEnabled)
        }
#endif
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

#if os(macOS)
    private var desktopLyricsBackgroundOpacityBinding: Binding<Double> {
        Binding(
            get: {
                DesktopLyricsPreference.clampedBackgroundOpacity(
                    desktopLyricsBackgroundOpacity
                )
            },
            set: { newValue in
                desktopLyricsBackgroundOpacity =
                    DesktopLyricsPreference.clampedBackgroundOpacity(newValue)
            }
        )
    }

    private var desktopLyricsBackgroundOpacityPercentage: Int {
        Int(
            (DesktopLyricsPreference.clampedBackgroundOpacity(
                desktopLyricsBackgroundOpacity
            ) * 100).rounded()
        )
    }
#endif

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
