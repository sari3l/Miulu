import SwiftData
import SwiftUI
struct LocalAlbumGridSection: View {
    let title: String
    let albums: [Album]

    var body: some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, 20)

                ResponsiveMediaGrid(
                    items: Array(albums.prefix(4)),
                    minimumCardWidth: 190,
                    maximumColumns: 4
                ) { album in
                    NavigationLink(value: Route.album(album.localID)) {
                        MediaCard(
                            title: album.name,
                            subtitle: album.yearText,
                            seed: albumArtworkSeed(album),
                            url: album.pictureID
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

struct CatalogAlbumGridSection: View {
    let title: String
    let albums: [MusicAlbumSnapshot]

    var body: some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, 20)

                ResponsiveMediaGrid(
                    items: Array(albums.prefix(4)),
                    minimumCardWidth: 190,
                    maximumColumns: 4
                ) { album in
                    NavigationLink(value: Route.catalogAlbum(album)) {
                        MediaCard(
                            title: album.title,
                            subtitle: album.artistNames.joined(separator: " / "),
                            seed: album.id.providerID,
                            url: album.artworkURL
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

struct TrackCollectionSummary: View {
    let trackCount: Int
    let totalDuration: TimeInterval

    var body: some View {
        Text(summaryText)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(
                .leading,
                PlaylistTrackColumnMetrics.outerHorizontalPadding
                    + PlaylistTrackColumnMetrics.favoriteWidth
                    + PlaylistTrackColumnMetrics.favoriteContentSpacing
                    + PlaylistTrackColumnMetrics.contentHorizontalPadding
            )
            .padding(
                .trailing,
                PlaylistTrackColumnMetrics.outerHorizontalPadding
            )
            .padding(.top, 32)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summaryText: String {
        let trackText = "\(max(0, trackCount)) 首歌曲"
        guard totalDuration.isFinite else { return trackText }

        let totalMinutes = Int((max(0, totalDuration) / 60).rounded())
        guard totalMinutes > 0 else { return trackText }
        guard totalMinutes > 60 else {
            return "\(trackText)，\(totalMinutes) 分钟"
        }

        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if minutes == 0 {
            return "\(trackText)，\(hours) 小时"
        }
        return "\(trackText)，\(hours) 小时 \(minutes) 分钟"
    }
}

struct CatalogAlbumHeroHeader: View {
    let album: MusicAlbumSnapshot
    let tracks: [MusicTrackSnapshot]

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        CollectionDetailHeader(
            hasTracks: !tracks.isEmpty,
            play: { play(tracks) },
            shuffle: { play(tracks.shuffled()) }
        ) {
            ArtworkView(
                seed: album.id.providerID,
                url: album.artworkURL,
                cornerRadius: 10,
                showsNote: false,
                targetSize: 900
            )
        } metadata: {
            VStack(alignment: .leading, spacing: 9) {
                Text(album.title)
                    .font(.largeTitle.weight(.bold))
                    .lineLimit(2)

                Text(album.artistNames.joined(separator: " / "))
                    .font(.title3)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    SourceBadge(source: album.source)

                    Text("\(tracks.count) 首")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .alert("无法播放专辑", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func play(_ snapshots: [MusicTrackSnapshot]) {
        guard !snapshots.isEmpty else { return }
        do {
            let queue = try snapshots.map {
                try CatalogSearchImporter.track(from: $0, in: modelContext)
            }
            guard let first = queue.first else { return }
            try modelContext.save()
            player.play(first, in: queue, context: modelContext)
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}
