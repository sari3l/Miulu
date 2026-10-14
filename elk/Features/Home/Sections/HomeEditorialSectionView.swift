import SwiftUI

struct HomeEditorialSectionView: View {
    let section: HomeEditorialSection
    let retry: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(section.slot.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(section.slot.subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
#if !os(iOS)
                Spacer(minLength: 8)
                if !section.playlists.isEmpty {
                    NavigationLink(value: Route.homeEditorialPlaylists(title: section.slot.title, playlists: section.playlists)) {
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看全部\(section.slot.title)")
                }
#endif
            }
            .padding(.horizontal, 20)

            if section.isLoading {
                SkeletonLoadingGroup {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(0..<4, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 7) {
                                    SkeletonBlock(cornerRadius: section.slot.isFeatured ? 18 : 10)
                                        .aspectRatio(section.slot.isFeatured && dynamicTypeSize.isAccessibilitySize ? 0.88 : 1, contentMode: .fit)
                                    if !section.slot.isFeatured {
                                        SkeletonBlock(cornerRadius: 4, isAnimated: false).frame(height: 34)
                                        SkeletonBlock(cornerRadius: 3, isAnimated: false).frame(width: 70, height: 12)
                                    }
                                }
                                .containerRelativeFrame(.horizontal) { width, _ in cardWidth(width) }
                            }
                        }
                    }
                    .contentMargins(.horizontal, 20, for: .scrollContent)
                    .scrollDisabled(true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在加载\(section.slot.title)")
            } else if section.unavailable {
                HStack {
                    Text("暂时没有可用的歌单").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("重新加载", action: retry).frame(minHeight: 44)
                }
                .padding(.horizontal, 20)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(section.playlists) { playlist in
                            HomeEditorialPlaylistCard(playlist: playlist, featured: section.slot.isFeatured)
                                .containerRelativeFrame(.horizontal) { width, _ in
                                    cardWidth(width)
                                }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, 20, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
            }
        }
    }

    private func cardWidth(_ width: CGFloat) -> CGFloat {
#if os(macOS)
        section.slot.isFeatured ? min(260, max(200, (width - 42) / 4 * 1.25)) : min(210, max(160, (width - 42) / 4))
#else
        if dynamicTypeSize.isAccessibilitySize { return max(240, width - 40) }
        return section.slot.isFeatured ? min(260, width * 0.6) : min(210, max(152, width * 0.43))
#endif
    }
}

private struct HomeEditorialPlaylistCard: View {
    let playlist: MusicPlaylistSnapshot
    var featured = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        MusicArtworkNavigationLink(value: Route.searchPlaylist(playlist), matchesArtworkOnly: true) {
            if featured {
                GeometryReader { geometry in
                    ArtworkView(seed: playlist.id, url: playlist.artworkURL, cornerRadius: 18,
                                showsNote: false, targetSize: max(geometry.size.width, geometry.size.height))
                }
                    .aspectRatio(dynamicTypeSize.isAccessibilitySize ? 0.88 : 1, contentMode: .fit)
                    .musicArtworkSource()
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(playlist.source.displayName).font(.caption.weight(.medium))
                            Text(MusicDisplayText.simplified(playlist.title)).font(.headline).lineLimit(3)
                        }
                        .foregroundStyle(.white)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 36)
                        .background {
                            LinearGradient(colors: [.clear, .black.opacity(0.8), .black.opacity(0.88)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 18))
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    GeometryReader { geometry in
                        ArtworkView(seed: playlist.id, url: playlist.artworkURL, cornerRadius: 10,
                                    showsNote: false, targetSize: max(geometry.size.width, geometry.size.height))
                    }
                        .aspectRatio(1, contentMode: .fit)
                        .musicArtworkSource()
                    Text(MusicDisplayText.simplified(playlist.title))
                        .font(.subheadline.weight(.medium)).lineLimit(2, reservesSpace: true)
                    Text(playlist.source.displayName).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(playlist.title)，\(playlist.source.displayName)")
        .accessibilityHint("打开歌单")
    }
}

struct HomeEditorialCollectionView: View {
    let title: String
    let playlists: [MusicPlaylistSnapshot]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 280 : 150), spacing: 18)],
                      alignment: .leading, spacing: 24) {
                ForEach(playlists) { playlist in
                    HomeEditorialPlaylistCard(playlist: playlist)
                }
            }
            .padding(20)
        }
        .navigationTitle(title)
    }
}
