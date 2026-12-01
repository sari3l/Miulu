#if os(iOS)
import SwiftUI

/// Scroll effects stay inside the lazy carousel. The parent only observes the
/// settled item's identity, rather than rebuilding library data on every frame.
struct MusicShelfCarousel: View {
    let items: [MusicShelfItem]
    let coverSize: CGFloat
    let reflectionHeight: CGFloat
    let width: CGFloat
    let playingItemID: String?
    let isPlaying: Bool
    @Binding var selection: String?
    let onActivate: (MusicShelfItem) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrollSelection: String?

    private var step: CGFloat { coverSize * 0.42 }
    private var selectedIndex: Int { items.firstIndex { $0.id == selection } ?? 0 }

    var body: some View {
        ZStack {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { indexed in
                        card(indexed.element)
                            .accessibilityIdentifier("music-shelf-cover-\(indexed.offset)")
                            .modifier(MusicShelfScrollEffect(
                                width: width, step: step, coverSize: coverSize, reduceMotion: reduceMotion
                            ))
                            .frame(width: step)
                            .zIndex(Double(items.count - abs(indexed.offset - selectedIndex)))
                    }
                }
                .scrollTargetLayout()
                // Keep centering space in the content so restoring a selected
                // item also works when a category is narrower than the viewport.
                .padding(.horizontal, max(0, (width - step) / 2))
            }
            .scrollTargetBehavior(.viewAligned(anchor: .center))
            .scrollPosition(id: $scrollSelection, anchor: .center)
            .scrollIndicators(.hidden)
        }
        .frame(width: width, height: coverSize + reflectionHeight + 4)
        .coordinateSpace(name: "music-shelf-viewport")
        .clipped()
        .accessibilityIdentifier("music-shelf-carousel")
        .onChange(of: items.map(\.id), initial: true) { _, ids in
            if selection == nil || !ids.contains(selection ?? "") { selection = ids.first }
            // Apply the saved item after the new scroll view has appeared.
            // Supplying it as the initial position double-counts safe-area insets.
            scrollSelection = selection
        }
        .onChange(of: selection) { _, id in
            scrollSelection = id
        }
        .onChange(of: scrollSelection) { _, id in
            // A disappearing scroll view can report nil; keep the tab's last item.
            guard let id, items.contains(where: { $0.id == id }) else { return }
            selection = id
        }
    }

    private func card(_ item: MusicShelfItem) -> some View {
        let state: MediaCardPlaybackState = item.id == playingItemID
            ? (isPlaying ? .playing : .paused) : .idle
        return Button {
            if selection == item.id {
                onActivate(item)
            } else {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { selection = item.id }
            }
        } label: {
            MusicShelfCover(item: item, size: coverSize, reflectionHeight: reflectionHeight, playbackState: state)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title)，\(item.subtitle)")
        .accessibilityHint(selection == item.id ? activationHint(item) : "移到中央")
        .accessibilityAddTraits(selection == item.id ? [.isSelected] : [])
    }

    private func activationHint(_ item: MusicShelfItem) -> String {
        switch item.content {
        case .album: "查看专辑歌曲"
        case .playlist: "打开歌单"
        case .song: "播放歌曲"
        }
    }
}

private struct MusicShelfScrollEffect: ViewModifier {
    let width: CGFloat
    let step: CGFloat
    let coverSize: CGFloat
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content.visualEffect { effect, geometry in
            let center = geometry.frame(in: .named("music-shelf-viewport")).midX
            let progress: CGFloat = (center - width / 2) / step
            let turn: CGFloat = max(-1, min(1, progress))
            let angle = reduceMotion ? 0.0 : Double(-turn * 56)
            let scale: CGFloat = 1 - abs(turn) * 0.08
            let offset: CGFloat = turn * coverSize * 0.34
            let opacity: Double = 1 - Double(min(abs(progress), 3)) * 0.10
            return effect
                .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
                .scaleEffect(scale)
                .offset(x: offset)
                .opacity(opacity)
        }
    }
}

private struct MusicShelfCover: View {
    let item: MusicShelfItem
    let size: CGFloat
    let reflectionHeight: CGFloat
    let playbackState: MediaCardPlaybackState

    var body: some View {
        VStack(spacing: 3) {
            artwork
                .overlay(alignment: .bottomTrailing) {
                    if playbackState == .playing || playbackState == .paused {
                        Label(
                            playbackState == .playing ? "播放中" : "已暂停",
                            systemImage: playbackState == .playing ? "waveform" : "pause.fill"
                        )
                        .font(.caption2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                        .padding(8)
                    }
                }
            artwork
                .scaleEffect(x: 1, y: -1)
                .frame(height: reflectionHeight, alignment: .top)
                .clipped()
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                .opacity(MusicShelfStyle.reflectionOpacity)
                .accessibilityHidden(true)
        }
        .frame(width: size)
        .contentShape(Rectangle())
    }

    private var artwork: some View {
        ArtworkView(seed: item.id, url: item.artworkURL, cornerRadius: 3, targetSize: size)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
#endif
