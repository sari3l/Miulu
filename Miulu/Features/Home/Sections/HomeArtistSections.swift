import SwiftUI

struct HomeArtistSections: View {
    let content: HomeArtistContent
    let retry: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if !content.profile.interests.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text(content.profile.title).font(.title2.bold())
                    .accessibilityAddTraits(.isHeader).padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 18) {
                        ForEach(content.profile.interests) { interest in
                            NavigationLink(value: Route.catalogArtist(interest.artist)) {
                                VStack(spacing: 8) {
                                    ArtworkView(seed: interest.id.providerID, url: interest.artist.artworkURL,
                                                showsNote: false, fallbackSystemImage: "person.fill", targetSize: 300)
                                        .frame(width: 112, height: 112).clipShape(.circle)
                                    Text(interest.artist.displayName).font(.subheadline.weight(.medium)).lineLimit(2)
                                    Text(interest.reason).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(width: dynamicTypeSize.isAccessibilitySize ? 170 : 128)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(interest.artist.displayName)，\(interest.reason)")
                            .accessibilityHint("打开艺人页面")
                        }
                    }
                }
                .contentMargins(.horizontal, 20, for: .scrollContent)
                if content.isLoading && content.works.isEmpty && content.releases.isEmpty {
                    ProgressView("正在查找他们的作品…").font(.subheadline).padding(.horizontal, 20)
                }
                if content.hasFailures {
                    HStack {
                        Text("部分艺人的作品暂时无法加载").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("重试", action: retry).frame(minWidth: 44, minHeight: 44).disabled(content.isLoading)
                    }.padding(.horizontal, 20)
                }
            }
            if !content.releases.isEmpty {
                albumShelf(title: "他们的新作", subtitle: "来自你听过或收藏的艺人 · 近半年发行", albums: content.releases)
            }
            ForEach(content.works) { work in
                VStack(alignment: .leading, spacing: 14) {
#if os(iOS)
                    Text("\(work.interest.artist.displayName) · 更多作品")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 20)
#else
                    NavigationLink(value: Route.catalogArtist(work.interest.artist)) {
                        HStack {
                            Text("\(work.interest.artist.displayName) · 更多作品").font(.title2.bold())
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
                        }.frame(minHeight: 44)
                    }
                    .buttonStyle(.plain).padding(.horizontal, 20)
#endif
                    albumsRow(work.albums)
                }
            }
        }
    }

    private func albumShelf(title: String, subtitle: String, albums: [MusicAlbumSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }.padding(.horizontal, 20)
            albumsRow(albums)
        }
    }

    private func albumsRow(_ albums: [MusicAlbumSnapshot]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(albums) { album in
                    CatalogPlayableAlbumCard(album: album)
                        .containerRelativeFrame(.horizontal) { width, _ in
                            dynamicTypeSize.isAccessibilitySize ? max(240, width - 40) : min(210, max(152, width * 0.43))
                        }
                }
            }.scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }
}

extension SearchState: HomeArtistContentLoading {
    func homeArtistSources(for artist: MusicArtistSnapshot) -> [CatalogEntityID] {
        artistTrackSources(for: artist)
    }

    func homeArtistAlbums(for artist: MusicArtistSnapshot) async throws -> [MusicAlbumSnapshot] {
        try await artistContent(for: artist, page: 1, limit: 24).albums.items
    }
}
