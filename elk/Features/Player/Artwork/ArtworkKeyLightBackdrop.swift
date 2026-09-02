import SwiftUI

struct ArtworkKeyLightBackdrop: View {
    let artworkReference: String?
    let fallbackSeed: String

    @State private var loadedPalette: LoadedArtworkBackdropPalette?

    var body: some View {
        let colors = resolvedColors

        ZStack {
            Color.black

            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    .init(0, 0), .init(0.52, 0), .init(1, 0),
                    .init(0, 0.48), .init(0.50, 0.43), .init(1, 0.52),
                    .init(0, 1), .init(0.48, 1), .init(1, 1),
                ],
                colors: [
                    colors[3], colors[1], colors[0],
                    colors[1], colors[0], colors[2],
                    colors[2], colors[3], colors[1],
                ]
            )
            .saturation(1.08)

            RadialGradient(
                colors: [colors[2].opacity(0.46), .clear],
                center: UnitPoint(x: 0.14, y: 0.12),
                startRadius: 0,
                endRadius: 760
            )
            .blendMode(.screen)

            RadialGradient(
                colors: [colors[0].opacity(0.30), .clear],
                center: UnitPoint(x: 0.88, y: 0.72),
                startRadius: 0,
                endRadius: 920
            )
            .blendMode(.screen)

            LinearGradient(
                colors: [
                    .white.opacity(0.045),
                    .clear,
                    .black.opacity(0.34),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            Color.black.opacity(artworkReference == nil ? 0.48 : 0.18)
        }
        .animation(.easeInOut(duration: 0.85), value: loadedPalette)
        .task(id: artworkReference) {
            await loadPalette()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }

    private var resolvedColors: [Color] {
        guard let loadedPalette,
              loadedPalette.reference == artworkReference,
              loadedPalette.palette.colors.count >= 4
        else {
            return ArtworkPalette.colors(from: fallbackSeed)
        }
        return loadedPalette.palette.colors.prefix(4).map {
            Color(red: $0.red, green: $0.green, blue: $0.blue)
        }
    }

    private func loadPalette() async {
        guard let artworkReference else {
            loadedPalette = nil
            return
        }
        let palette = await ArtworkBackdropPaletteProvider.shared.palette(
            for: artworkReference
        )
        guard !Task.isCancelled, let palette else { return }

        let loaded = LoadedArtworkBackdropPalette(
            reference: artworkReference,
            palette: palette
        )
        if loadedPalette != loaded {
            loadedPalette = loaded
        }
    }
}

private struct LoadedArtworkBackdropPalette: Equatable {
    let reference: String
    let palette: ArtworkBackdropPalette
}

