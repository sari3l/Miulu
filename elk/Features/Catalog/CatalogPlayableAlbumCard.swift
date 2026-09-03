import SwiftData
import SwiftUI

struct CatalogPlayableAlbumCard: View {
    let album: MusicAlbumSnapshot
    var sourceTracks: [MusicTrackSnapshot] = []

    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(\.modelContext) private var modelContext
    @State private var isLoadingPlayback = false
    @State private var isShowingError = false
    @State private var errorMessage = ""

    var body: some View {
        PlayableMediaCard(
            title: album.title,
            subtitle: album.artistNames.joined(separator: " / "),
            seed: String(describing: album.id),
            url: album.artworkURL,
            navigationValue: Route.catalogAlbum(album),
            playbackState: playbackState,
            playbackAction: playbackAction,
            navigationAccessibilityLabel: "查看专辑\(album.title)"
        )
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var playbackState: MediaCardPlaybackState {
        guard isCurrent else {
            return isLoadingPlayback ? .loading : .idle
        }
        if isLoadingPlayback || player.isResolving { return .loading }
        return player.isPlaying ? .playing : .paused
    }

    private var isCurrent: Bool {
        player.queueOriginCatalogAlbumID == album.id
    }

    private var hasReachedEnd: Bool {
        isCurrent && !player.isPlaying && player.progress >= 0.999
    }

    private func playbackAction() {
        if isCurrent {
            if hasReachedEnd {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        Task { await playAlbum() }
    }

    @MainActor
    private func playAlbum() async {
        guard !isLoadingPlayback else { return }
        isLoadingPlayback = true
        defer { isLoadingPlayback = false }

        let snapshots: [MusicTrackSnapshot]
        do {
            snapshots = try await CatalogAlbumTrackResolver.resolve(
                album: album,
                seedTracks: sourceTracks,
                search: search
            )
        } catch is CancellationError {
            return
        } catch {
            present(error)
            return
        }

        guard !snapshots.isEmpty else {
            errorMessage = "当前音乐服务没有返回这张专辑的歌曲。"
            isShowingError = true
            return
        }

        do {
            let queue = try snapshots.map {
                try CatalogSearchImporter.track(from: $0, in: modelContext)
            }
            guard let first = queue.first else { return }
            try modelContext.save()
            player.play(
                first,
                in: queue,
                context: modelContext,
                originCatalogAlbumID: album.id,
                originTitle: album.title
            )
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

@MainActor
enum CatalogAlbumTrackResolver {
    static func resolve(
        album: MusicAlbumSnapshot,
        seedTracks: [MusicTrackSnapshot],
        search: SearchState
    ) async throws -> [MusicTrackSnapshot] {
        var resolved = seedTracks.filter { track in
            track.source == album.source && track.albumSnapshot?.id == album.id
        }
        var seen = Set(resolved.map(\.id))
        var seenPageTracks = Set<MusicTrackSnapshot.ID>()
        var pageNumber = 1

        if album.source == .joox,
           !album.providerID.isEmpty,
           !album.providerID.hasPrefix("display:") {
            while true {
                try Task.checkCancellation()
                let page = try await search.albumTracks(
                    for: album,
                    page: pageNumber,
                    limit: 50
                )
                try Task.checkCancellation()

                let previousPageTrackCount = seenPageTracks.count
                seenPageTracks.formUnion(page.items.map(\.id))
                let madeProgress = seenPageTracks.count > previousPageTrackCount
                resolved.append(
                    contentsOf: page.items.filter { seen.insert($0.id).inserted }
                )

                if !page.hasMore || !madeProgress { break }
                pageNumber += 1
            }
            return resolved
        }

        let route = CatalogQueryRoute(query: album.title, source: album.source)
        while true {
            let loadedPage = await search.page(
                for: route,
                number: pageNumber,
                limit: 50
            )

            try Task.checkCancellation()
            guard let page = loadedPage else {
                throw MusicServiceError.requestFailed("没有收到音乐服务的响应")
            }
            if let message = page.errorMessage {
                throw MusicServiceError.requestFailed(message)
            }

            let previousPageTrackCount = seenPageTracks.count
            seenPageTracks.formUnion(page.tracks.map(\.id))
            let madeProgress = seenPageTracks.count > previousPageTrackCount
            let matching = page.tracks.filter { track in
                track.source == album.source && track.albumSnapshot?.id == album.id
            }
            resolved.append(contentsOf: matching.filter { seen.insert($0.id).inserted })

            if !page.hasMore || !madeProgress { break }
            pageNumber += 1
        }

        return resolved
    }
}
