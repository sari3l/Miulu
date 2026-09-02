import SwiftUI

struct SourceBadge: View {
    let source: CatalogSource
    var isEmphasized = false

    var body: some View {
        Label(source.displayName, systemImage: source.systemImage)
            .font(.caption2.weight(.medium))
            .foregroundStyle(isEmphasized ? Color.white.opacity(0.9) : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(badgeBackground, in: Capsule())
            .labelStyle(.titleOnly)
            .fixedSize()
            .accessibilityLabel("来源：\(source.displayName)")
    }

    private var badgeBackground: Color {
        isEmphasized ? Color.white.opacity(0.16) : Color.secondary.opacity(0.12)
    }
}

func albumArtworkSeed(_ album: Album) -> String {
    "\(album.sourceRaw):\(album.providerID)"
}

func artistArtworkSeed(_ artist: Artist) -> String {
    "\(artist.sourceRaw):\(artist.providerID)"
}
