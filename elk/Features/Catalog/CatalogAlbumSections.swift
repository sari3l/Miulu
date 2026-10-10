import SwiftData
import SwiftUI

struct LocalAlbumGridSection: View {
    let title: String
    let albums: [Album]
    var playbackQueues: [UUID: [Track]] = [:]

    var body: some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(MusicDisplayText.simplified(title))
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, 20)

                ResponsiveMediaGrid(
                    items: Array(albums.prefix(4)),
                    minimumCardWidth: 190,
                    maximumColumns: 4
                ) { album in
                    LibraryPlayableAlbumCard(
                        album: album,
                        subtitle: album.yearText,
                        playbackQueue: playbackQueues[album.localID]
                    )
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

struct CatalogAlbumGridSection: View {
    let title: String
    let albums: [MusicAlbumSnapshot]
    var sourceTracks: [MusicTrackSnapshot] = []

    var body: some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(MusicDisplayText.simplified(title))
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, 20)

                ResponsiveMediaGrid(
                    items: Array(albums.prefix(4)),
                    minimumCardWidth: 190,
                    maximumColumns: 4
                ) { album in
                    CatalogPlayableAlbumCard(
                        album: album,
                        sourceTracks: sourceTracks
                    )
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
                    + PlaylistTrackColumnMetrics.contentLeadingPadding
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
        AlbumDetailHero(
            title: album.title, artistName: album.artistNames.joined(separator: " / "),
            artworkURL: album.artworkURL, seed: album.id.providerID,
            trackCount: tracks.count,
            details: album.releaseDate?.formatted(.dateTime.year()) ?? "",
            artistRoute: album.artists.first.map { Route.catalogArtist($0) },
            play: { play(tracks) }, shuffle: { play(tracks.shuffled()) }
        )
        .alert("无法播放专辑", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func play(_ snapshots: [MusicTrackSnapshot]) {
        guard !snapshots.isEmpty else { return }
        player.playCatalog(snapshots[0], in: snapshots, context: modelContext,
                           originCatalogAlbumID: album.id, originTitle: album.title)
    }
}

/// Both the complete album and the library subset use the same header geometry.
struct AlbumDetailHero: View {
    let title: String
    let artistName: String
    let artworkURL: String?
    let seed: String
    let trackCount: Int
    var details = ""
    var artistRoute: Route? = nil
    let play: () -> Void
    let shuffle: () -> Void
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
#if os(iOS)
        IOSMusicDetailHero(artwork: artworkURL, seed: seed, isArtist: false,
                           canPlay: trackCount > 0, play: play, shuffle: shuffle) {
            VStack(spacing: 6) {
                Text(MusicDisplayText.simplified(title)).font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                if let artistRoute {
                    NavigationLink(value: artistRoute) {
                        Text(MusicDisplayText.simplified(artistName)).font(.title3)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }.buttonStyle(.plain)
                        .navigationLinkIndicatorVisibility(.hidden)
                } else {
                    Text(MusicDisplayText.simplified(artistName)).font(.title3)
                }
                Text([details, "\(trackCount) 首歌曲"].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
#else
        CollectionDetailHeader(hasTracks: trackCount > 0, play: play, shuffle: shuffle, spreadsMetadata: true) {
            ArtworkView(seed: seed, url: artworkURL, cornerRadius: 10, showsNote: false, targetSize: 900)
        } metadata: {
            VStack(alignment: .leading, spacing: 9) {
                Text(MusicDisplayText.simplified(title)).font(.largeTitle.weight(.bold)).lineLimit(2)
                if let artistRoute {
                    NavigationLink(value: artistRoute) {
                        Text(MusicDisplayText.simplified(artistName)).font(.title3)
                            .foregroundStyle(appTheme.accentText(in: colorScheme))
                    }.buttonStyle(.plain)
                } else {
                    Text(MusicDisplayText.simplified(artistName)).font(.title3).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Text("\(trackCount) 首")
                    if !details.isEmpty { Text(details) }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
        }
#endif
    }
}
