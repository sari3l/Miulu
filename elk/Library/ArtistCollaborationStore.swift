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
        graph.record(Array(tracks.suffix(500)))
        graph.trim(to: 1_000)
        guard graph != previous, let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = try JSONEncoder().encode(graph)
            while data.count > 4 * 1024 * 1024, !graph.recordings.isEmpty {
                graph.trim(to: graph.recordings.count / 2)
                data = try JSONEncoder().encode(graph)
            }
            try data.write(to: fileURL, options: .atomic)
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

    func clear() throws {
        graph = ArtistCollaborationGraph()
        hasLoaded = true
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    func diskUsage() -> Int64 {
        guard let fileURL else { return 0 }
        return (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
    }

    private func loadIfNeeded() {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            if (try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 4 * 1024 * 1024 {
                try FileManager.default.removeItem(at: fileURL)
                return
            }
            graph = try JSONDecoder().decode(ArtistCollaborationGraph.self, from: Data(contentsOf: fileURL))
            graph.trim(to: 1_000)
        } catch {
            logger.error("Unable to load artist collaboration graph: \(error.localizedDescription, privacy: .public)")
        }
    }
}
