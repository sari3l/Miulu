import SwiftUI
import SwiftData

struct HomeView: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Query private var recentPlaylists: [Playlist]
    @Query(filter: #Predicate<Playlist> { $0.isFeatured == true }, sort: \Playlist.name)
    private var featured: [Playlist]
    @Query(sort: \Album.addedAt, order: .reverse) private var albums: [Album]

    init() {
        let recentlyPlayed = PlaylistKind.recentlyPlayed.rawValue
        _recentPlaylists = Query(
            filter: #Predicate<Playlist> { $0.kindRaw == recentlyPlayed }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
#if os(macOS)
                homeHeader
                personalBanner
                familyBanner
#else
                Text(greeting)
                    .font(.largeTitle.weight(.bold))
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
#endif

                Shelf(title: "最近播放", items: recentTracks) { track in
                    Button {
                        player.play(
                            track,
                            in: recentTracks,
                            context: modelContext,
                            originPlaylist: recentPlaylist
                        )
                    } label: {
                        MediaCard(
                            title: track.name,
                            subtitle: track.artistName,
                            seed: track.coverSeed,
                            url: track.coverURL
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("播放\(track.name)，\(track.artistName)")
                }

                Shelf(title: "为你精选", items: featured.filter { $0.kind != .radio }) { playlist in
                    NavigationLink(value: Route.playlist(playlist.localID)) {
                        MediaCard(
                            title: playlist.name,
                            subtitle: playlist.descriptionText,
                            seed: playlist.coverSeed,
                            url: playlist.pictureID
                        )
                    }
                    .buttonStyle(.plain)
                }

                Shelf(title: "新专速递", items: Array(albums.prefix(10))) { album in
                    NavigationLink(value: Route.album(album.localID)) {
                        MediaCard(
                            title: album.name,
                            subtitle: album.artistName,
                            seed: albumArtworkSeed(album),
                            url: album.pictureID
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 110)
        }
#if os(macOS)
        .navigationTitle("")
#else
        .navigationTitle("主页")
#endif
    }

#if os(macOS)
    private var homeHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("主页")
                .font(.system(size: 34, weight: .bold))
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)
        }
        .padding(.horizontal, 28)
        .padding(.top, 6)
    }

    private var personalBanner: some View {
        Button {
            startListening()
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.93, green: 0.08, blue: 0.22),
                                Color(red: 1.0, green: 0.18, blue: 0.46),
                                Color(red: 1.0, green: 0.38, blue: 0.62),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                VStack(spacing: 0) {
                    Text("专属你的音乐")
                        .font(.title2.weight(.semibold))
                        .padding(.top, 28)
                    Spacer(minLength: 12)
                    HStack(spacing: 8) {
                        Image(systemName: "music.note")
                            .font(.system(size: 54, weight: .bold))
                        Text("elk")
                            .font(.system(size: 64, weight: .bold))
                            .tracking(-1.5)
                    }
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    Spacer(minLength: 12)
                    VStack(spacing: 6) {
                        Text("开始畅听")
                            .font(.headline.weight(.semibold))
                        Text("方案将以 ¥12.00/月的价格自动续期，直到取消为止。")
                            .font(.subheadline)
                            .opacity(0.92)
                    }
                    .padding(.bottom, 28)
                }
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 300)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 28)
    }

    private var familyBanner: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.62, green: 0.05, blue: 0.32),
                            Color(red: 0.92, green: 0.08, blue: 0.28),
                            Color(red: 0.55, green: 0.04, blue: 0.18),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            VStack(spacing: 0) {
                Text("全家一起畅听音乐")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.top, 22)
                Spacer(minLength: 8)
                Image(systemName: "plus")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                Spacer(minLength: 48)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .padding(.horizontal, 28)
    }

    private func startListening() {
        if let mix = featured.first(where: { $0.kind != .radio }),
           let track = mix.orderedTracks.first
        {
            player.play(
                track,
                in: mix.orderedTracks,
                context: modelContext,
                originPlaylist: mix
            )
        } else if let track = recentTracks.first {
            player.play(
                track,
                in: recentTracks,
                context: modelContext,
                originPlaylist: recentPlaylist
            )
        }
    }
#endif

    private var recentPlaylist: Playlist? {
        recentPlaylists.first
    }

    private var recentTracks: [Track] {
        recentPlaylist?.orderedEntries.compactMap(\.track) ?? []
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "早上好"
        case 12..<18: "下午好"
        default: "晚上好"
        }
    }
}
