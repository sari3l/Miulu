#if os(iOS) || MIULU_PLAYER_DESTINATION_TEST
import Foundation

@MainActor
struct IOSPlayerTrackDestination: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let route: Route

    /// `nil` means that only the pending catalogue payload can decide. Keep
    /// provider-reference decoding and route construction out of view updates.
    static func hasDestinations(
        for track: Track,
        pending: IOSPlayerPendingNavigationAvailability? = nil
    ) -> Bool? {
        if track.source == .mock { return !track.artists.isEmpty || track.album != nil }
        // Both routes exist regardless of whether a pending payload is valid.
        if !track.artists.isEmpty || !track.albumName.isEmpty { return true }
        if let data = track.pendingCatalogSnapshotData {
            guard pending?.data == data else { return nil }
            if let available = pending?.hasSnapshotDestinations { return available }
        }
        // Match UnifiedRecordingStore.snapshot's fallback, including the
        // distinction between a projection's entityRecord and localRecord.
        if let record = track.displayValue {
            return !record.artistNames.isEmpty
                || !record.albumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !track.artistNames.isEmpty
    }

    static func destinations(for track: Track) -> [Self] {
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
        let snapshot = track.pendingCatalogSnapshotData
            .flatMap { try? JSONDecoder().decode(MusicTrackSnapshot.self, from: $0) }
            ?? UnifiedRecordingStore.snapshot(track)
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

/// Only the exceptional snapshot-only queue entry needs asynchronous decoding.
/// Retain its bytes with the answer so an old completion cannot enable another
/// entry or a same-ID payload replacement. No routes or model objects are cached.
nonisolated struct IOSPlayerPendingNavigationAvailability: Sendable {
    let data: Data
    let hasSnapshotDestinations: Bool?

    private init(data: Data) {
        self.data = data
        if let snapshot = try? JSONDecoder().decode(MusicTrackSnapshot.self, from: data) {
            hasSnapshotDestinations = !snapshot.artistSnapshots.isEmpty
                || !snapshot.artists.isEmpty || snapshot.albumSnapshot != nil
        } else {
            hasSnapshotDestinations = nil
        }
    }

    static func decode(_ data: Data) async throws -> Self {
        try Task.checkCancellation()
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let value = Self(data: data)
            try Task.checkCancellation()
            return value
        }
        let value = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
        try Task.checkCancellation()
        return value
    }
}
#endif

#if os(iOS)
import SwiftUI
import UIKit

struct IOSPlayerTrackNavigationMenu: View {
    @State private var pendingAvailability: IOSPlayerPendingNavigationAvailability?
    let track: Track
    let onNavigate: (Route) -> Void
    let onPresentationChange: (Bool) -> Void

    var body: some View {
        let available = IOSPlayerTrackDestination.hasDestinations(for: track, pending: pendingAvailability)
        let pendingRequest = available == nil ? track.pendingCatalogSnapshotData : nil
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
        .disabled(available != true)
        .accessibilityValue(track.isFavorite ? "已喜欢" : "")
        .task(id: pendingRequest) {
            guard let pendingRequest,
                  let value = try? await IOSPlayerPendingNavigationAvailability.decode(pendingRequest),
                  !Task.isCancelled,
                  track.pendingCatalogSnapshotData == pendingRequest
            else { return }
            pendingAvailability = value
        }
    }
}
#endif
