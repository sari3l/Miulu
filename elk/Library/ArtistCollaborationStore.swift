import Foundation
import OSLog

/// Separate from SwiftData provider models: browsing learns compact graph
/// evidence without importing a second library of tracks and albums.
actor ArtistCollaborationStore {
    static let shared = ArtistCollaborationStore(fileURL: URL.applicationSupportDirectory
        .appending(path: "elk/artist-collaborations-v1.json"))

    private let fileURL: URL?
    private var graph = ArtistCollaborationGraph()
    private var hasLoaded = false
    private let logger = Logger(subsystem: "elk", category: "ArtistCollaborations")

    init(fileURL: URL?) { self.fileURL = fileURL }

    func record(_ tracks: [MusicTrackSnapshot]) {
        guard !Task.isCancelled else { return }
        loadIfNeeded()
        let previous = graph
        graph.record(tracks)
        guard graph != previous, let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(graph).write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Unable to persist artist collaboration graph: \(error.localizedDescription, privacy: .public)")
        }
    }

    func collaborators(of artist: MusicArtistSnapshot) -> [ArtistCollaborator] {
        loadIfNeeded()
        return graph.collaborators(of: artist)
    }

    func identity(for artist: MusicArtistSnapshot) -> MusicArtistSnapshot? {
        loadIfNeeded()
        return graph.identity(for: artist)
    }

    private func loadIfNeeded() {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            graph = try JSONDecoder().decode(ArtistCollaborationGraph.self, from: Data(contentsOf: fileURL))
        } catch {
            logger.error("Unable to load artist collaboration graph: \(error.localizedDescription, privacy: .public)")
        }
    }
}
