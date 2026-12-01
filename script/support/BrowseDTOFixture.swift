import Foundation
import SwiftData

/// Real SQLite fixtures exercise the production detached ModelActor reader.
@MainActor final class BrowseDTOFixture {
    let directory: URL
    let container: ModelContainer
    let context: ModelContext
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("miulu-browse-dto-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [
            ModelConfiguration(url: directory.appendingPathComponent("fixture.store"))
        ])
        context = ModelContext(container)
        context.autosaveEnabled = false
    }
    func publish() async throws {
        try context.save()
        try await LibraryReadStore.reload(in: context)
    }
    func cleanup() { try? FileManager.default.removeItem(at: directory) }
}
