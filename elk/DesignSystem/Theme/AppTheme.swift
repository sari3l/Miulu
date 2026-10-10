import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case northern = "northern"
    case nativeAdaptive = "nativeAdaptive"

    static let storageKey = "elk.theme.selection.v1"
    private static let nativeAccent: Color = .pink

    var id: String { rawValue }

    var name: String {
        switch self {
        case .northern:
            "北境"
        case .nativeAdaptive:
            "原生红"
        }
    }

    var detail: String {
        switch self {
        case .northern:
            "深色炭黑背景，搭配雪白、冰灰与钢蓝。"
        case .nativeAdaptive:
            "跟随系统明暗，使用 Miulu 原有的红色强调色。"
        }
    }

    var tint: Color {
        switch self {
        case .northern:
            Palette.steelBlue
        case .nativeAdaptive:
            Self.nativeAccent
        }
    }

    var accentForeground: Color {
        switch self {
        case .northern:
            return Palette.ice
        case .nativeAdaptive:
            return Self.nativeAccent
        }
    }

    func accentText(in colorScheme: ColorScheme) -> Color {
        switch self {
        case .northern:
            return Palette.ice
        case .nativeAdaptive:
            if colorScheme == .light {
                return Color(
                    red: 216.0 / 255.0,
                    green: 27.0 / 255.0,
                    blue: 96.0 / 255.0
                )
            }
            return Self.nativeAccent
        }
    }

    var background: Color {
        switch self {
        case .northern:
            Palette.charcoal
        case .nativeAdaptive:
            .clear
        }
    }

    enum Palette {
        static let charcoal = Color(
            red: 8.0 / 255.0,
            green: 13.0 / 255.0,
            blue: 16.0 / 255.0
        )
        static let snow = Color(
            red: 245.0 / 255.0,
            green: 247.0 / 255.0,
            blue: 250.0 / 255.0
        )
        static let ice = Color(
            red: 203.0 / 255.0,
            green: 211.0 / 255.0,
            blue: 218.0 / 255.0
        )
        static let steelBlue = Color(
            red: 75.0 / 255.0,
            green: 97.0 / 255.0,
            blue: 115.0 / 255.0
        )
        static let destructive = Color(
            red: 198.0 / 255.0,
            green: 42.0 / 255.0,
            blue: 44.0 / 255.0
        )
    }
}

extension EnvironmentValues {
    @Entry var appTheme: AppTheme = .northern
    @Entry var systemAppColorScheme: ColorScheme? = nil
}

/// Reads the system appearance before applying the selected theme to its
/// descendants. Keeping the read and write on different view boundaries
/// prevents a dark override from being mistaken for the system appearance
/// when switching back to the native theme.
struct AppThemeContainer<Content: View>: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.systemAppColorScheme) private var inheritedSystemColorScheme
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .northern

    private let drawsBackground: Bool
    @ViewBuilder let content: Content

    init(
        drawsBackground: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.drawsBackground = drawsBackground
        self.content = content()
    }

    var body: some View {
        let nativeColorScheme = inheritedSystemColorScheme ?? systemColorScheme
        content
            .background {
                if drawsBackground, theme == .northern {
                    theme.background.ignoresSafeArea()
                }
            }
            .tint(theme.tint)
            .environment(\.systemAppColorScheme, nativeColorScheme)
            .environment(
                \.colorScheme,
                theme == .northern ? .dark : nativeColorScheme
            )
            .environment(\.appTheme, theme)
    }
}
