import SwiftData
import SwiftUI

struct ArtistHeroHeader: View {
    let name: String
    let artworkSeed: String
    let artworkURL: String?
    let tracks: [Track]
    let remoteTracks: [MusicTrackSnapshot]
    let artist: MusicArtistSnapshot

    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appTheme) private var appTheme
    @State private var errorMessage = ""
    @State private var isShowingError = false
    @State private var preferredArtworkURL: String?

    private struct ArtworkLookup: Hashable {
        let artist: MusicArtistSnapshot
        let recordings: [MusicTrackSnapshot]
    }

    private var artworkLookup: ArtworkLookup {
        let recordings = remoteTracks.isEmpty ? tracks.prefix(24).map { track in
            var snapshot = UnifiedRecordingStore.snapshot(track)
            snapshot.artistSnapshots = track.artists.map { RelatedArtistItem.snapshot($0) }
            return snapshot
        } : Array(remoteTracks.prefix(24))
        return ArtworkLookup(artist: artist, recordings: recordings)
    }

    var body: some View {
        Group {
#if os(iOS)
            IOSMusicDetailHero(artwork: preferredArtworkURL ?? artworkURL, seed: artworkSeed,
                               isArtist: true, canPlay: !tracks.isEmpty || !remoteTracks.isEmpty,
                               play: play) {
                Text(MusicDisplayText.simplified(name))
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
            }
#else
        ZStack(alignment: .bottomLeading) {
            ArtworkView(
                seed: artworkSeed,
                url: preferredArtworkURL ?? artworkURL,
                cornerRadius: 0,
                showsNote: false,
                targetSize: 1200
            )
            .frame(maxWidth: .infinity)
            .frame(height: 320)
            .clipped()
            .overlay {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.68)],
                    startPoint: .center,
                    endPoint: .bottom
                )
            }

            HStack(alignment: .bottom, spacing: 14) {
                Button(action: play) {
                    Image(systemName: "play.fill")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(appTheme.tint, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(tracks.isEmpty && remoteTracks.isEmpty)
                .accessibilityLabel("播放\(name)的歌曲")

                VStack(alignment: .leading, spacing: 4) {
                    Text(MusicDisplayText.simplified(name))
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(.white)
                }
            }
            .padding(24)
        }
#endif
        }
        .accessibilityElement(children: .contain)
        .task(id: artworkLookup) {
            let lookup = artworkLookup
            let preferred = await search.artistHeroArtwork(for: lookup.artist, recordings: lookup.recordings)
            guard !Task.isCancelled else { return }
            preferredArtworkURL = preferred
        }
        .alert("播放失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func play() {
        if let first = tracks.first {
            player.play(
                first,
                in: tracks,
                context: modelContext,
                originTitle: name
            )
            return
        }
        guard !remoteTracks.isEmpty else { return }
        player.playCatalog(remoteTracks[0], in: remoteTracks, context: modelContext, originTitle: name)
    }
}

struct RelatedArtistsSection: View {
    static let backgroundColor = Color.primary.opacity(0.04)

    var title = "相关艺人"
    let artists: [RelatedArtistItem]

    var body: some View {
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(MusicDisplayText.simplified(title))
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, 20)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(artists) { artist in
                            NavigationLink(value: artist.route) {
                                VStack(spacing: 8) {
                                    ArtworkView(
                                        seed: artist.artworkSeed,
                                        url: artist.artworkURL,
                                        cornerRadius: 999,
                                        showsNote: false,
                                        targetSize: 240
                                    )
                                    .frame(width: 116, height: 116)
                                    .overlay {
                                        if artist.artworkURL == nil {
                                            Image(systemName: "person.fill")
                                                .font(.system(size: 38, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.86))
                                                .accessibilityHidden(true)
                                        }
                                    }

                                    Text(artist.name)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text("\(artist.appearanceCount) 首歌曲")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 124)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.bottom, 8)
                }
                .padding(.horizontal, 20)
            }
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Use release metadata when present; preserve the provider's ordering otherwise.
struct ArtistLatestReleaseSection: View {
    let albums: [MusicAlbumSnapshot]
    let tracks: [MusicTrackSnapshot]
    let destination: Route
    @State private var usesWideLayout = true

    private var latestAlbum: MusicAlbumSnapshot? {
        albums.filter { $0.releaseDate != nil }.max {
            $0.releaseDate! < $1.releaseDate!
        } ?? albums.first
    }

    var body: some View {
        Group {
#if os(iOS)
            VStack(alignment: .leading, spacing: 26) {
                if let album = latestAlbum {
                    MusicArtworkNavigationLink(value: Route.catalogAlbum(album), matchesArtworkOnly: true) {
                        HStack(spacing: 14) {
                            ArtworkView(seed: album.providerID, url: album.artworkURL,
                                        cornerRadius: 8, showsNote: false, targetSize: 200)
                                .frame(width: 88, height: 88)
                                .musicArtworkSource()
                            VStack(alignment: .leading, spacing: 5) {
                                Text(album.releaseDate?.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_Hans_CN"))) ?? "近期专辑")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(MusicDisplayText.simplified(album.title)).font(.headline).lineLimit(2)
                                Text(MusicDisplayText.simplified(album.artistNames.joined(separator: " / ")))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(.white.opacity(0.10), in: .rect(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)
                }
                ranking
            }
#else
            if usesWideLayout {
                HStack(alignment: .top, spacing: 28) {
                    if let album = latestAlbum { releaseCard(album).frame(width: 350) }
                    ranking.frame(minWidth: 0, maxWidth: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    if let album = latestAlbum { releaseCard(album) }
                    ranking
                }
            }
#endif
        }
        .padding(.horizontal, 20)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width >= 350 + 28 + 330 + 40
        } action: { usesWideLayout = $0 }
    }

    private var ranking: some View {
        CatalogTopTracksSection(title: "歌曲排行", tracks: tracks, destination: destination, horizontalInset: 0)
    }

    private func releaseCard(_ album: MusicAlbumSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(album.releaseDate == nil ? "近期专辑" : "最新专辑")
                .font(.title2.bold())
            HStack(alignment: .center, spacing: 16) {
                CatalogPlayableAlbumCard(album: album, sourceTracks: tracks, showsMetadata: false)
                    .frame(width: ArtistRankingLayout.contentHeight, height: ArtistRankingLayout.contentHeight)
                VStack(alignment: .leading, spacing: 6) {
                    if let date = album.releaseDate {
                        Text(date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_Hans_CN"))))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    NavigationLink(value: Route.catalogAlbum(album)) {
                        Text(MusicDisplayText.simplified(album.title))
                            .font(.title3.weight(.semibold))
                            .lineLimit(3)
                    }
                    .buttonStyle(.plain)
                    Text(MusicDisplayText.simplified(album.artistNames.joined(separator: " / ")))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    CatalogFavoriteButton(target: .album(album))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.circle)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
