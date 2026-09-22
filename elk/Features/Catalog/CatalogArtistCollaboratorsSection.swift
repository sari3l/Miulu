import SwiftUI

struct CatalogArtistCollaboratorsSection: View {
    let artist: MusicArtistSnapshot
    let seedTracks: [MusicTrackSnapshot]
    @Environment(SearchState.self) private var search
    @State private var state = ArtistCollaborationsState()
    @State private var loadRequest = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RelatedArtistsSection(title: "合作艺人", artists: state.collaborators.map {
                RelatedArtistItem(id: UnifiedCatalogIdentity.key($0.id), artist: $0.artist,
                                  appearanceCount: $0.recordingCount, route: .catalogArtist($0.artist))
            })
            if state.isLoading {
                ProgressView("正在查找合作艺人…")
                    .controlSize(.small)
                    .padding(20)
            } else if state.hasMore {
                VStack(alignment: .leading, spacing: 8) {
                    if let message = state.errorMessage {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                    Button(state.errorMessage == nil ? "继续查找合作艺人" : "重试加载合作艺人") {
                        loadRequest += 1
                    }
                    .buttonStyle(.borderless)
                }
                .padding(20)
            }
        }
        .background(RelatedArtistsSection.backgroundColor)
        .task(id: loadRequest) {
            await state.prepare(for: artist, seeds: seedTracks, sources: search.artistTrackSources(for: artist))
            guard !Task.isCancelled else { return }
            if loadRequest == 0 {
                await state.loadInitialBatch { id, page, limit in
                    try await search.artistTracks(for: id, page: page, limit: limit)
                }
            } else {
                await state.loadMore { id, page, limit in
                    try await search.artistTracks(for: id, page: page, limit: limit)
                }
            }
        }
    }
}
