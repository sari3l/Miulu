#if os(iOS)
import CryptoKit
import Foundation
import UIKit

@MainActor
enum ElkWidgetArtworkCache {
    private static func fileName(reference: String) -> String {
        SHA256.hash(data: Data(reference.utf8)).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    static func cachedFileName(reference: String, store: ElkWidgetSnapshotStore) -> String? {
        let name = fileName(reference: reference)
        guard let url = store.artworkURL(fileName: name), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return name
    }

    static func prepare(reference: String, store: ElkWidgetSnapshotStore) async -> String? {
        if let cached = cachedFileName(reference: reference, store: store) { return cached }
        let name = fileName(reference: reference)
        guard let url = store.artworkURL(fileName: name),
              let request = ArtworkImageRequest(reference: reference, targetSize: 512, displayScale: 1) else { return nil }
        do {
            let data: Data
            if let request = PyncmdArtworkRequest(reference: reference) {
                data = try await PyncmdArtworkCache.shared.data(for: request)
            } else if let remote = URL(string: reference) {
                data = try await RemoteArtworkCache.shared.data(for: remote)
            } else { return nil }
            guard !Task.isCancelled,
                  let image = await ArtworkImagePipeline.shared.image(data: data, for: request),
                  let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.82) else { return nil }
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                 ofItemAtPath: url.path)
            return name
        } catch { return nil }
    }

    /// Keep a small grace cache for timelines the system hasn't replaced yet.
    static func prune(store: ElkWidgetSnapshotStore, keeping names: Set<String>) {
        guard let folder = store.directory?.appendingPathComponent("Artwork", isDirectory: true),
              let files = try? FileManager.default.contentsOfDirectory(at: folder,
                  includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let extra = files.filter { !names.contains($0.lastPathComponent) }.sorted {
            let left = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let right = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return left > right
        }
        for file in extra.dropFirst(24) { try? FileManager.default.removeItem(at: file) }
    }
}
#endif
