import Foundation

/// Filesystem and ImageIO validation never occupy the byte-cache actor. Writes
/// are opportunistic; callers can display downloaded data before persistence.
actor ArtworkDiskStore {
    private let directory: URL
    private let location: MiuluCacheDisk.Location
    private let maximumSize: Int
    private let maximumCount: Int
    private var generation: UUID
    private var estimatedSize: Int?
    private var estimatedCount = 0
    private var writesSinceScan = 0

    init(directory: URL, location: MiuluCacheDisk.Location, maximumSize: Int,
         maximumCount: Int, generation: UUID) {
        self.directory = directory
        self.location = location
        self.maximumSize = maximumSize
        self.maximumCount = maximumCount
        self.generation = generation
    }

    func data(forKey key: String, generation: UUID,
              validate: @Sendable (Data) -> Bool) -> Data? {
        guard self.generation == generation, !Task.isCancelled else { return nil }
        let url = directory.appendingPathComponent(key)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        guard validate(data) else {
            try? FileManager.default.removeItem(at: url)
            estimatedSize = nil
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path)
        return data
    }

    func store(_ data: Data, forKey key: String, generation: UUID) {
        guard self.generation == generation else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(key)
            let oldSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            try data.write(to: url, options: .atomic)
            if let size = estimatedSize {
                estimatedSize = max(0, size - (oldSize ?? 0)) + data.count
                if oldSize == nil { estimatedCount += 1 }
            }
            writesSinceScan += 1
            // A full directory scan is amortized across a batch. When full,
            // prune with headroom so every subsequent cover need not rescan.
            if estimatedSize == nil || writesSinceScan >= 64
                || (estimatedSize ?? 0) > maximumSize || estimatedCount > maximumCount {
                prune()
            }
        } catch {
            // Persistence must not prevent a valid memory-cached cover displaying.
            estimatedSize = nil
        }
    }

    func usage() throws -> Int64 { try MiuluCacheDisk.usage(at: location) }

    func clear(generation: UUID) throws {
        self.generation = generation
        estimatedSize = nil
        estimatedCount = 0
        writesSinceScan = 0
        try MiuluCacheDisk.removeContents(at: location)
    }

    private func prune() {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return }
        let entries = urls.compactMap { url -> Entry? in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return Entry(url: url, size: max(0, values.fileSize ?? 0),
                         accessed: values.contentModificationDate ?? .distantPast)
        }
        var size = entries.reduce(0) { $0 + $1.size }
        var count = entries.count
        if size > maximumSize || count > maximumCount {
            let targetSize = maximumSize * 9 / 10
            let targetCount = maximumCount * 9 / 10
            for entry in entries.sorted(by: { $0.accessed < $1.accessed }) {
                guard size > targetSize || count > targetCount else { break }
                do {
                    try FileManager.default.removeItem(at: entry.url)
                    size -= entry.size
                    count -= 1
                } catch { continue }
            }
        }
        estimatedSize = size
        estimatedCount = count
        writesSinceScan = 0
    }

    private struct Entry {
        let url: URL
        let size: Int
        let accessed: Date
    }
}

nonisolated struct ArtworkDataResult: Sendable {
    let data: Data
    let needsPersistence: Bool
}
