import SwiftUI

struct MusicPlaylistAdditionFeedback: Identifiable {
    let id = UUID()
    let destinations: [LibraryCollectionStore.PlaylistAdditionOutcome.Destination]
    var trackCount: Int { LibraryCollectionStore.PlaylistAdditionOutcome(destinations: destinations).addedTrackCount }
    var singlePlaylist: LibraryPlaylistValue? { destinations.count == 1 ? destinations.first?.playlist : nil }
    var message: String {
        if trackCount == 0 { return "歌曲已在\(singlePlaylist == nil ? "所选" : "此")播放列表中" }
        if singlePlaylist != nil { return "已添加 \(trackCount) 首歌曲" }
        return "已将 \(trackCount) 首歌曲添加到 \(destinations.count) 个播放列表"
    }
}

extension Notification.Name {
    static let musicPlaylistAdded = Notification.Name("Miulu.playlistAdded")
}

private struct MusicPlaylistAdditionFeedbackModifier: ViewModifier {
    let bottomInset: CGFloat
    @State private var pending: MusicPlaylistAdditionFeedback?
    @State private var visible: MusicPlaylistAdditionFeedback?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let visible {
                    Group {
                        if let playlist = visible.singlePlaylist {
                            Button {
                                self.visible = nil; pending = nil
                                NotificationCenter.default.post(name: .musicNavigate, object: MusicNavigationRequest(route: .playlist(playlist.localID)))
                            } label: { toast(visible) }
                            .buttonStyle(.plain)
                            .accessibilityHint("打开\(playlist.name)")
                        } else {
                            toast(visible).allowsHitTesting(false)
                        }
                    }
                    .padding(.horizontal, 24).padding(.bottom, bottomInset)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .accessibilityIdentifier("playlist-addition-feedback")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .musicPlaylistAdded)) { notification in
                guard let result = notification.object as? MusicPlaylistAdditionFeedback else { return }
                pending = result
            }
            .task(id: pending?.id) {
                guard let result = pending else { return }
                do {
                    // Let the picker finish dismissing before starting the visible interval.
                    try await Task.sleep(for: .milliseconds(350))
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { visible = result }
                    try await Task.sleep(for: .seconds(1))
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { visible = nil }
                } catch {}
            }
    }

    private func toast(_ result: MusicPlaylistAdditionFeedback) -> some View {
        HStack(spacing: 10) {
            if let playlist = result.singlePlaylist {
                ArtworkView(seed: playlist.localID.uuidString, url: playlist.resolvedArtworkURL, targetSize: 40)
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(result.message).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Text(playlist.name).lineLimit(1)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }.font(.subheadline.weight(.medium))
                }
            } else {
                Image(systemName: "text.badge.plus").font(.title3)
                Text(result.message).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .foregroundStyle(.primary)
        .background(.regularMaterial, in: .rect(cornerRadius: 18))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        .frame(maxWidth: 440)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    func musicPlaylistAdditionFeedback(bottomInset: CGFloat = 140) -> some View {
        modifier(MusicPlaylistAdditionFeedbackModifier(bottomInset: bottomInset))
    }
}
