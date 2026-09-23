#if os(iOS)
import SwiftUI

struct IOSSearchResultsView: View {
    let query: String
    let result: SourceSearchResult?
    let bestResults: [BestSearchResult]
    let playlists: [Playlist]
    let isLoading: Bool

    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme
    @State private var category: SearchCategory = .best

    private enum SearchCategory: String, CaseIterable, Identifiable {
        case best = "最佳结果"
        case artists = "艺人"
        case albums = "专辑"
        case songs = "歌曲"
        case playlists = "播放列表"

        var id: Self { self }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            Section {
                if isLoading {
                    if result == nil {
                        TrackListSkeleton(rowCount: 7)
                            .padding(.top, 16)
                    } else {
                        ProgressView("正在更新搜索结果…")
                            .font(.subheadline)
                            .padding(.vertical, 16)
                    }
                }
                if let message = result?.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                }
                resultRows
                if !isLoading && categoryIsEmpty {
                    ContentUnavailableView("没有找到\(category.rawValue)", systemImage: "magnifyingglass")
                        .padding(.vertical, 24)
                }
            } header: {
                categoryPicker
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .onChange(of: query) { _, _ in category = .best }
    }

    private var categoryPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(SearchCategory.allCases) { item in
                    Button {
                        category = item
                    } label: {
                        Text(item.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(category == item ? appTheme.accentText(in: colorScheme) : .primary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(
                                category == item ? appTheme.accentText(in: colorScheme).opacity(0.18) : .clear,
                                in: .capsule
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(category == item ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 10)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private var resultRows: some View {
        switch category {
        case .best:
            ForEach(bestResults) { item in
                switch item {
                case .track(let track): songRow(track)
                case .artist(let artist): artistRow(artist)
                case .album(let album): albumRow(album)
                }
            }
            ForEach(remainingTracks) { track in songRow(track) }
            ForEach(playlists.prefix(3)) { playlist in playlistRow(playlist) }
        case .artists:
            ForEach(result?.artists ?? []) { artist in artistRow(artist) }
        case .albums:
            ForEach(result?.albums ?? []) { album in albumRow(album) }
        case .songs:
            ForEach(result?.tracks ?? []) { track in songRow(track) }
        case .playlists:
            ForEach(playlists) { playlist in playlistRow(playlist) }
        }
    }

    private func songRow(_ track: MusicTrackSnapshot) -> some View {
        RemoteTrackRow(
            result: track,
            playbackQueue: result?.tracks ?? [],
            playbackQueueTitle: "“\(query)”的搜索结果"
        )
        .overlay(alignment: .bottom) { rowSeparator }
    }

    private func artistRow(_ artist: MusicArtistSnapshot) -> some View {
        NavigationLink(value: Route.catalogArtist(artist)) {
            destinationLabel(title: artist.name, subtitle: "艺人", seed: String(describing: artist.id), artwork: artist.artworkURL, isArtist: true)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { rowSeparator }
    }

    private func albumRow(_ album: MusicAlbumSnapshot) -> some View {
        NavigationLink(value: Route.catalogAlbum(album)) {
            destinationLabel(title: album.title, subtitle: "专辑 · \(album.artistNames.joined(separator: " / "))", seed: String(describing: album.id), artwork: album.artworkURL)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { rowSeparator }
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        NavigationLink(value: Route.playlist(playlist.localID)) {
            destinationLabel(title: playlist.name, subtitle: "播放列表", seed: playlist.coverSeed, artwork: playlist.pictureID)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { rowSeparator }
    }

    private func destinationLabel(title: String, subtitle: String, seed: String, artwork: String?, isArtist: Bool = false) -> some View {
        HStack(spacing: 14) {
            ArtworkView(seed: seed, url: artwork, cornerRadius: isArtist ? 28 : 5, targetSize: 56)
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(MusicDisplayText.simplified(title))
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(MusicDisplayText.simplified(subtitle))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 44)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var rowSeparator: some View {
        Divider().padding(.leading, 70)
    }

    private var remainingTracks: [MusicTrackSnapshot] {
        let shownIDs = Set(bestResults.compactMap { item -> String? in
            if case .track(let track) = item { return track.id }
            return nil
        })
        return (result?.tracks ?? []).filter { !shownIDs.contains($0.id) }
    }

    private var categoryIsEmpty: Bool {
        switch category {
        case .best: bestResults.isEmpty && remainingTracks.isEmpty && playlists.isEmpty
        case .artists: result?.artists.isEmpty ?? true
        case .albums: result?.albums.isEmpty ?? true
        case .songs: result?.tracks.isEmpty ?? true
        case .playlists: playlists.isEmpty
        }
    }
}
#endif
