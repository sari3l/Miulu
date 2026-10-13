import SwiftUI

extension EnvironmentValues {
    @Entry var musicArtworkNamespace: Namespace.ID? = nil
    @Entry var musicArtworkSourceID: UUID? = nil
    @Entry var miniPlayerArtworkSourceID: UUID? = nil
#if os(iOS)
    @Entry var miniPlayerPlayPauseSourceID: UUID? = nil
    @Entry var miniPlayerNextSourceID: UUID? = nil
#endif
}

/// Each rendered entry owns its identity, so the same album in two shelves
/// never competes for the return transition.
struct MusicArtworkNavigationLink<Label: View>: View {
    let value: Route
    var matchesArtworkOnly = false
    @ViewBuilder let label: Label
    @State private var sourceID = UUID()

    var body: some View {
#if os(iOS)
        NavigationLink(value: Route.artwork(value, sourceID: sourceID)) {
            label
                .musicArtworkSource(id: matchesArtworkOnly ? nil : sourceID)
                .environment(\.musicArtworkSourceID, matchesArtworkOnly ? sourceID : nil)
        }
#else
        NavigationLink(value: value) { label }
#endif
    }
}

extension View {
    func musicArtworkSource(id: UUID?) -> some View {
        modifier(MusicArtworkSource(id: id))
    }

    /// Applied to the image inside a link label, excluding its text and controls.
    func musicArtworkSource() -> some View {
        modifier(InheritedMusicArtworkSource())
    }

    func musicArtworkZoom(sourceID: UUID?) -> some View {
        modifier(MusicArtworkZoom(sourceID: sourceID))
    }
}

private struct InheritedMusicArtworkSource: ViewModifier {
    @Environment(\.musicArtworkSourceID) private var sourceID

    func body(content: Content) -> some View {
        content.musicArtworkSource(id: sourceID)
    }
}

private struct MusicArtworkSource: ViewModifier {
    let id: UUID?
    @Environment(\.musicArtworkNamespace) private var namespace

    @ViewBuilder
    func body(content: Content) -> some View {
#if os(iOS)
        if let id, let namespace {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
#else
        content
#endif
    }
}

private struct MusicArtworkZoom: ViewModifier {
    let sourceID: UUID?
    @Environment(\.musicArtworkNamespace) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
#if os(iOS)
        if let sourceID, let namespace, !reduceMotion {
            content.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            content
        }
#else
        content
#endif
    }
}

#if os(iOS)
/// Selection and presentation travel together through the playback request,
/// including catalogue queues that finish preparing asynchronously.
struct IOSNowPlayingArtworkButton<Label: View>: View {
    let title: String
    let isCurrent: Bool
    let play: () -> Void
    var matchesArtworkOnly = false
    @ViewBuilder let label: Label
    @Environment(PlayerController.self) private var player
    @State private var sourceID = UUID()

    var body: some View {
        Button {
            if isCurrent {
                player.presentNowPlaying(from: sourceID)
            } else {
                player.selectAndPresentNowPlaying(from: sourceID, perform: play)
            }
        } label: {
            label
                .musicArtworkSource(id: matchesArtworkOnly ? nil : sourceID)
                .environment(\.musicArtworkSourceID, matchesArtworkOnly ? sourceID : nil)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开\(title)的播放器")
        .accessibilityHint(isCurrent ? "打开完整播放器" : "播放歌曲并打开完整播放器")
    }
}
#endif
