import SwiftUI

extension View {
    func musicDetailStyle(title: String, artwork: String?) -> some View {
#if os(iOS)
        modifier(IOSMusicDetailStyle(artwork: artwork))
#else
        collectionDetailNavigationTitle(title)
#endif
    }
}

#if os(iOS)
extension EnvironmentValues {
    @Entry var musicDetailSurface = Color(red: 0.12, green: 0.12, blue: 0.13)
}

private struct IOSMusicDetailStyle: ViewModifier {
    let artwork: String?
    @State private var surface = Color(red: 0.12, green: 0.12, blue: 0.13)

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 0, for: .scrollContent)
            // The system reserves the current expanded/inline accessory height.
            // Add only the breathing room between the final row and that safe area.
            .safeAreaPadding(.bottom, 24)
            .background(surface.ignoresSafeArea())
            .environment(\.musicDetailSurface, surface)
            .environment(\.colorScheme, .dark)
            .foregroundStyle(.white)
            .tint(.white)
            .collectionDetailNavigationTitle("")
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .ignoresSafeArea(.container, edges: .top)
            .task(id: artwork) {
                guard let artwork,
                      let palette = await ArtworkBackdropPaletteProvider.shared.palette(for: artwork),
                      !Task.isCancelled, let color = palette.colors.first else { return }
                surface = Color(red: color.red * 0.72, green: color.green * 0.72, blue: color.blue * 0.72)
            }
    }
}

struct IOSMusicDetailHero<Metadata: View>: View {
    let artwork: String?
    let seed: String
    let isArtist: Bool
    let canPlay: Bool
    let play: () -> Void
    var shuffle: () -> Void = {}
    @ViewBuilder let metadata: Metadata
    @Environment(\.musicDetailSurface) private var surface

    var body: some View {
        ArtworkView(seed: seed, url: artwork, cornerRadius: 0, showsNote: false, targetSize: 900)
            .aspectRatio(0.72, contentMode: .fit)
            .overlay {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.08), location: 0),
                    .init(color: .clear, location: 0.36),
                    .init(color: surface.opacity(0.35), location: 0.60),
                    .init(color: surface, location: 0.93),
                    .init(color: surface, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 18) {
                    metadata
                        .multilineTextAlignment(.center)
                    if isArtist {
                        Button(action: play) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 28, weight: .semibold))
                                .offset(x: 2)
                                .foregroundStyle(surface)
                                .frame(width: 68, height: 68)
                                .background(.white, in: .circle)
                        }
                        .accessibilityLabel("播放艺人歌曲")
                        .disabled(!canPlay)
                    } else {
                        HStack(spacing: 16) {
                            Button(action: shuffle) {
                                Image(systemName: "shuffle")
                                    .font(.title3.weight(.semibold))
                                    .frame(width: 46, height: 46)
                                    .background(.white.opacity(0.15), in: .circle)
                            }
                            .accessibilityLabel("随机播放专辑")
                            Button(action: play) {
                                Label("播放", systemImage: "play.fill")
                                    .font(.headline)
                                    .foregroundStyle(surface)
                                    .frame(maxWidth: 240, minHeight: 46)
                                    .background(.white, in: .capsule)
                            }
                            Color.clear.frame(width: 46, height: 46).accessibilityHidden(true)
                        }
                        .disabled(!canPlay)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
            }
    }
}
#endif
