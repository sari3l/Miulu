import SwiftUI

/// The shared identity and action alignment for desktop music account settings.
struct MusicAccountSettingsRowLayout<Avatar: View, Actions: View>: View {
    private let title: String
    private let subtitle: String
    private let avatar: Avatar
    private let actions: Actions

    init(
        title: String,
        subtitle: String,
        @ViewBuilder avatar: () -> Avatar,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.subtitle = subtitle
        self.avatar = avatar()
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 14) {
                avatar
                    .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 16)
            actions
        }
    }
}
