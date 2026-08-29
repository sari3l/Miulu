import SwiftUI
import SwiftData

struct BrowseView: View {
    @Query(filter: #Predicate<Playlist> { $0.isFeatured == true }, sort: \Playlist.title)
    private var featured: [Playlist]
    @Query(
        filter: #Predicate<Track> { $0.isInLibrary == true },
        sort: \Track.addedAt,
        order: .reverse
    ) private var tracks: [Track]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                featuredShelf
                latestSongs
            }
            .padding(.bottom, 16)
        }
        .navigationTitle("新发现")
    }

    private var heroPlaylists: [Playlist] {
        featured.filter { $0.kind != .radio }
    }

    private var featuredShelf: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 16) {
                ForEach(heroPlaylists) { playlist in
                    NavigationLink(value: Route.playlist(playlist.sourceKey)) {
                        FeaturedPlaylistCard(playlist: playlist)
                    }
                    .buttonStyle(.plain)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        .scrollTargetBehavior(.viewAligned)
    }

    private var latestSongs: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink(value: Route.librarySongs) {
                HStack(spacing: 4) {
                    Text("最新歌曲")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)

            ForEach(Array(tracks.prefix(8))) { track in
                TrackRow(track: track)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 4)
            }
        }
    }
}

private struct FeaturedPlaylistCard: View {
    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("更新的播放列表")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(playlist.title)
                .font(.title2.weight(.bold))
                .lineLimit(1)
            Text(playlist.subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            ArtworkView(seed: playlist.artworkSeed, url: playlist.artworkURL, cornerRadius: 16, showsNote: false)
                .aspectRatio(1.6, contentMode: .fit)
                .overlay(alignment: .bottomLeading) {
                    Text(playlist.title)
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(.white)
                        .shadow(radius: 8)
                        .padding(20)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .containerRelativeFrame(.horizontal) { width, _ in
            max(width - 48, 280)
        }
    }
}
