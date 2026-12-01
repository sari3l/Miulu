import Foundation
import Observation

/// The account store shares network work; this owner makes each page waiter
/// independently cancellable without leaving a retained page in `.loading`.
@Observable @MainActor
final class HomeRecommendationContent {
    private var states: [CatalogSource: HomeSourceRecommendationState] = [:]
    @ObservationIgnored private var loads: [CatalogSource: Load] = [:]

    private struct Load {
        let id: UUID
        let previous: HomeSourceRecommendationState
    }

    func state(for source: CatalogSource, accountID: String?, sessionVersion: UInt64) -> HomeSourceRecommendationState {
        guard let state = states[source], state.loadedAccountID == accountID,
              state.loadedSessionVersion == sessionVersion else { return HomeSourceRecommendationState() }
        return state
    }

    func load(for source: CatalogSource, accountID: String?, sessionVersion: UInt64,
              isCurrentContext: () -> Bool,
              fetch: () async throws -> MusicHomeRecommendations) async {
        guard !Task.isCancelled else { return }
        guard let accountID else {
            loads[source] = nil
            states[source] = HomeSourceRecommendationState()
            return
        }
        var previous = loads[source]?.previous ?? state(for: source, accountID: accountID, sessionVersion: sessionVersion)
        if previous.loadedAccountID != accountID || previous.loadedSessionVersion != sessionVersion {
            previous = HomeSourceRecommendationState(loadedAccountID: accountID, loadedSessionVersion: sessionVersion)
        }
        let id = UUID()
        loads[source] = Load(id: id, previous: previous)
        var loading = previous
        loading.phase = .loading
        states[source] = loading
        defer {
            if loads[source]?.id == id {
                loads[source] = nil
                if states[source]?.phase == .loading { states[source] = previous }
            }
        }
        do {
            let recommendations = try await fetch()
            try Task.checkCancellation()
            guard loads[source]?.id == id, isCurrentContext() else { return }
            let tracks = Self.transientTracks(Array(recommendations.tracks.prefix(30)))
            let playlists = recommendations.playlists.map(HomeRecommendedPlaylist.init)
            states[source] = HomeSourceRecommendationState(
                phase: playlists.isEmpty && tracks.isEmpty ? .empty : .loaded,
                playlists: playlists, tracks: tracks,
                loadedAccountID: accountID, loadedSessionVersion: sessionVersion
            )
        } catch is CancellationError {
            // The owning waiter restores its prior snapshot in defer. A newer
            // request owns its own loading state and cannot be cleared here.
        } catch {
            guard !Task.isCancelled, loads[source]?.id == id, isCurrentContext() else { return }
            var failed = previous
            failed.phase = .failed(error.localizedDescription)
            states[source] = failed
        }
    }

    private static func transientTracks(_ snapshots: [MusicTrackSnapshot]) -> [Track] {
        snapshots.compactMap { snapshot in
            let playbackID = snapshot.playbackID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !playbackID.isEmpty else { return nil }
            return Track(
                source: snapshot.source, providerID: snapshot.catalogID, playbackID: playbackID,
                providerType: snapshot.providerType, name: snapshot.title, artistNames: snapshot.artists,
                albumID: snapshot.albumSnapshot?.providerID, albumName: snapshot.album,
                pictureID: snapshot.artworkReference, lyricID: snapshot.lyricID,
                duration: snapshot.duration, isInLibrary: false
            )
        }
    }
}
