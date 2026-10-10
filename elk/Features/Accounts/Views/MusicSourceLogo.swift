import SwiftUI

enum MusicSourceBrand {
    static let neteaseRed = Color(red: 0.91, green: 0.06, blue: 0.10)
    static let qqLime = Color(red: 0.68, green: 0.78, blue: 0.08)
}

struct MusicSourceLogo: View {
    let source: CatalogSource
    let isLoggedIn: Bool

    var body: some View {
        Group {
            switch source {
            case .netease:
                Image("NeteaseMusicLogo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(isLoggedIn ? MusicSourceBrand.neteaseRed : Color.secondary)
            case .qq:
                Image("QQMusicLogo")
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .saturation(isLoggedIn ? 1 : 0)
                    .brightness(isLoggedIn ? 0 : -0.12)
                    .opacity(isLoggedIn ? 1 : 0.72)
            default:
                Image(systemName: "music.note")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityHidden(true)
    }
}
