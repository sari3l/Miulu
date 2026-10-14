import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Durable user-selected covers, separate from evictable network artwork caches.
actor LocalPlaylistArtworkStore {
    static let shared = LocalPlaylistArtworkStore()
    private static let prefix = "playlist-artwork:"

    enum CoverError: LocalizedError {
        case invalidImage
        var errorDescription: String? { "无法读取这张图片，请选择其他图片。" }
    }

    nonisolated static func recognizes(_ reference: String) -> Bool {
        reference.hasPrefix(prefix)
    }

    func prepare(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw CoverError.invalidImage }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CoverError.invalidImage }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CoverError.invalidImage }
        return output as Data
    }

    func save(_ data: Data) throws -> String {
        let reference = Self.prefix + UUID().uuidString
        let url = try location(reference)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return reference
    }

    func data(for reference: String) throws -> Data {
        try Data(contentsOf: location(reference), options: .mappedIfSafe)
    }

    func remove(_ reference: String) {
        guard let url = try? location(reference) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func location(_ reference: String) throws -> URL {
        guard Self.recognizes(reference), let id = UUID(uuidString: String(reference.dropFirst(Self.prefix.count)))
        else { throw CoverError.invalidImage }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                          appropriateFor: nil, create: true)
            .appendingPathComponent("PlaylistArtwork", isDirectory: true)
            .appendingPathComponent(id.uuidString + ".jpg")
    }
}
