import SwiftData
import SwiftUI

struct ArtistHeroHeader: View {
    let name: String
    let artworkSeed: String
    let artworkURL: String?
    let sourceName: String?
    let tracks: [Track]
    let remoteTracks: [MusicTrackSnapshot]

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appTheme) private var appTheme
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkView(
                seed: artworkSeed,
                url: artworkURL,
                cornerRadius: 0,
                showsNote: false,
                targetSize: 1200
            )
            .frame(maxWidth: .infinity)
            .frame(height: 320)
            .clipped()
            .backgroundExtensionEffect()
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
                    Text(name)
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(.white)
                    if let sourceName {
                        Text(sourceName)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.78))
                    }
                }
            }
            .padding(24)
        }
        .accessibilityElement(children: .contain)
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
        do {
            let queue = try remoteTracks.map {
                try CatalogSearchImporter.track(from: $0, in: modelContext)
            }
            guard let first = queue.first else { return }
            try modelContext.save()
            player.play(
                first,
                in: queue,
                context: modelContext,
                originTitle: name
            )
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}

struct RelatedArtistsSection: View {
    static let backgroundColor = Color.primary.opacity(0.04)

    var title = "相关艺人"
    let artists: [RelatedArtistItem]

    var body: some View {
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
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

struct RelatedArtistItem: Identifiable {
    let id: String
    let name: String
    let artworkURL: String?
    let artworkSeed: String
    let appearanceCount: Int
    let route: Route

    static func localArtists(in tracks: [Track]) -> [RelatedArtistItem] {
        struct Accumulator {
            var count: Int
            var localArtist: Artist?
            var source: CatalogSource
            var artworkURL: String?
        }

        var values: [String: Accumulator] = [:]
        var names: [String: String] = [:]

        for track in tracks {
            var candidates: [(name: String, artist: Artist?, artwork: String?)] = []
            if !track.artists.isEmpty {
                candidates.append(contentsOf: track.artists.map {
                    ($0.name, $0, $0.artworkURL)
                })
            } else if let artist = track.album?.artist {
                candidates.append((artist.name, artist, artist.artworkURL))
            } else {
                candidates.append(contentsOf: track.artistNames.map {
                    ($0, nil, nil)
                })
            }

            var seenInTrack: Set<String> = []
            for candidate in candidates {
                let trimmed = candidate.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let key = "\(track.source.rawValue):\(CatalogCollectionSupport.normalized(trimmed))"
                guard seenInTrack.insert(key).inserted else { continue }
                names[key] = trimmed
                let existing = values[key]
                values[key] = Accumulator(
                    count: (existing?.count ?? 0) + 1,
                    localArtist: existing?.localArtist ?? candidate.artist,
                    source: track.source,
                    artworkURL: existing?.artworkURL ?? candidate.artwork
                )
            }
        }

        return values.map { key, value in
            let name = names[key] ?? "未知艺人"
            if let localArtist = value.localArtist,
               !localArtist.providerID.hasPrefix("search-track:") {
                return RelatedArtistItem(
                    id: key,
                    name: name,
                    artworkURL: localArtist.artworkURL,
                    artworkSeed: artistArtworkSeed(localArtist),
                    appearanceCount: value.count,
                    route: .artist(localArtist.localID)
                )
            }
            let snapshot = MusicArtistSnapshot(
                source: value.source,
                providerID: value.localArtist?.providerID
                    ?? "display:\(CatalogCollectionSupport.normalized(name))",
                name: name,
                artworkURL: value.localArtist?.artworkURL ?? value.artworkURL
            )
            return RelatedArtistItem(
                id: key,
                name: name,
                artworkURL: value.localArtist?.artworkURL ?? value.artworkURL,
                artworkSeed: key,
                appearanceCount: value.count,
                route: .catalogArtist(snapshot)
            )
        }
        .sorted {
            $0.appearanceCount == $1.appearanceCount
                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                : $0.appearanceCount > $1.appearanceCount
        }
    }

    static func catalogArtists(in tracks: [MusicTrackSnapshot]) -> [RelatedArtistItem] {
        var snapshots: [CatalogEntityID: MusicArtistSnapshot] = [:]
        var counts: [CatalogEntityID: Int] = [:]
        for track in tracks {
            for artist in CatalogCollectionSupport.uniqued(track.artistSnapshots, by: \.id) {
                snapshots[artist.id] = artist
                counts[artist.id, default: 0] += 1
            }
        }
        return snapshots.values.map { artist in
            RelatedArtistItem(
                id: "\(artist.source.rawValue):\(artist.providerID)",
                name: artist.name,
                artworkURL: artist.artworkURL,
                artworkSeed: artist.providerID,
                appearanceCount: counts[artist.id, default: 0],
                route: .catalogArtist(artist)
            )
        }
        .sorted {
            $0.appearanceCount == $1.appearanceCount
                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                : $0.appearanceCount > $1.appearanceCount
        }
    }

    static func catalogCollaborators(
        in tracks: [MusicTrackSnapshot],
        excluding artist: MusicArtistSnapshot
    ) -> [RelatedArtistItem] {
        catalogArtists(in: tracks).filter { item in
            if !artist.providerID.hasPrefix("display:") {
                return item.id != "\(artist.source.rawValue):\(artist.providerID)"
            }
            return CatalogCollectionSupport.normalized(item.name)
                != CatalogCollectionSupport.normalized(artist.name)
        }
    }
}
