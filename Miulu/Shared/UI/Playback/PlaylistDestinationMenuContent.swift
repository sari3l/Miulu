import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Captures the selected song before playback or the underlying row can change.
struct PlaylistCreationRequest: Identifiable {
    let id = UUID()
    let track: Track
}

extension View {
    func playlistCreationSheet(item: Binding<PlaylistCreationRequest?>) -> some View {
        sheet(item: item) { request in
            CreateLocalPlaylistSheet(initialTrack: request.track)
        }
#if os(macOS)
        .onAppear { MacPlaylistMenuSeparator.install() }
#endif
    }
}

struct PlaylistDestinationMenuContent: View {
    let destinations: [LibraryPlaylistValue]
    let onCreate: () -> Void
    let onAdd: (LibraryPlaylistValue) -> Void

    var body: some View {
        Button("创建歌单", systemImage: "plus", action: onCreate)
            .accessibilityIdentifier("playlist-create")

#if !os(macOS)
        if !groups.isEmpty {
            Divider()
        }
#endif

        ForEach(groups) { group in
            Section(group.title) {
                ForEach(group.playlists) { playlist in
                    Button(playlist.name) { onAdd(playlist) }
                }
            }
        }
    }

    private struct DestinationGroup: Identifiable {
        let id: String
        let title: String
        let playlists: [LibraryPlaylistValue]
    }

    private var groups: [DestinationGroup] { Self.groups(for: destinations) }

    private static func groups(for destinations: [LibraryPlaylistValue]) -> [DestinationGroup] {
        var groups: [DestinationGroup] = []
        let local = destinations.filter { $0.ownership == .local }
        if !local.isEmpty {
            groups.append(.init(id: "local", title: "Miulu 混合歌单", playlists: local))
        }
        for source in CatalogSource.allCases {
            let playlists = destinations.filter { $0.ownership == .account && $0.source == source }
            if !playlists.isEmpty {
                groups.append(.init(id: source.rawValue, title: "\(source.displayName)歌单", playlists: playlists))
            }
        }
        return groups
    }

#if os(iOS)
    static func uiElements(destinations: [LibraryPlaylistValue], onCreate: @escaping () -> Void,
                           onAdd: @escaping (LibraryPlaylistValue) -> Void) -> [UIMenuElement] {
        let create = UIAction(title: "创建歌单", image: UIImage(systemName: "plus")) { _ in onCreate() }
        return [create] + groups(for: destinations).map { group in
            UIMenu(title: group.title, options: .displayInline, children: group.playlists.map { playlist in
                UIAction(title: playlist.name) { _ in onAdd(playlist) }
            })
        }
    }
#endif
}
