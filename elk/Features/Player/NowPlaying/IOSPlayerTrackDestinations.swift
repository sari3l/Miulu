#if os(iOS)
import SwiftUI
import UIKit

struct IOSPlayerTrackDestination: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let route: Route

    static func destinations(for track: Track) -> [Self] {
        let snapshot = track.pendingCatalogSnapshotData
            .flatMap { try? JSONDecoder().decode(MusicTrackSnapshot.self, from: $0) }
            ?? UnifiedRecordingStore.snapshot(track)
        var result: [Self] = []
        if track.source == .mock {
            result += track.artists.map {
                Self(id: "artist:\($0.localID)", title: "前往艺人", subtitle: $0.name,
                     symbol: "music.mic", route: .artist($0.localID))
            }
            if let album = track.album {
                result.append(Self(id: "album:\(album.localID)", title: "前往专辑", subtitle: album.name,
                                   symbol: "square.stack", route: .album(album.localID)))
            }
            return result
        }
        let artists = !snapshot.artistSnapshots.isEmpty ? snapshot.artistSnapshots
            : !track.artists.isEmpty ? track.artists.map { RelatedArtistItem.snapshot($0) }
            : snapshot.artists.map {
                MusicArtistSnapshot(source: track.source, providerID: "display:\($0)", name: $0)
            }
        var seen = Set<CatalogEntityID>()
        for artist in artists where seen.insert(artist.id).inserted {
            result.append(Self(id: "artist:\(artist.source.rawValue):\(artist.providerID)", title: "前往艺人",
                               subtitle: artist.name, symbol: "music.mic", route: .catalogArtist(artist)))
        }
        let album = snapshot.albumSnapshot ?? (!track.albumName.isEmpty ? MusicAlbumSnapshot(
            source: track.source, providerID: track.albumID ?? "display:\(track.albumName)",
            title: track.albumName, artists: artists, artworkURL: track.coverURL
        ) : nil)
        if let album {
            result.append(Self(id: "album:\(album.source.rawValue):\(album.providerID)", title: "前往专辑",
                               subtitle: album.title, symbol: "square.stack", route: .catalogAlbum(album)))
        }
        return result
    }
}

struct IOSPlayerTrackNavigationMenu: View {
    let track: Track
    let onNavigate: (Route) -> Void
    let onPresentationChange: (Bool) -> Void

    var body: some View {
        IOSPlayerMenuButton(accessibilityTitle: "\(track.name)，\(track.artistName)，前往艺人或专辑",
                            onPresentationChange: onPresentationChange) {
            let destinations = IOSPlayerTrackDestination.destinations(for: track)
            return UIMenu(children: destinations.map { destination in
                let action = UIAction(title: destination.title, image: UIImage(systemName: destination.symbol)) { _ in
                    onNavigate(destination.route)
                }
                action.subtitle = destination.subtitle
                return action
            })
        }
        .disabled(IOSPlayerTrackDestination.destinations(for: track).isEmpty)
    }
}
#endif
