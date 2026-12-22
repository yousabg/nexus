import Foundation

/// A project owns a folder on disk; every session in it works in that folder.
/// Projects are explicit and persisted (unlike the old cwd-derived grouping).
struct Project: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    let directory: String
    let createdAt: Date

    var directoryURL: URL { URL(fileURLWithPath: directory) }

    init(id: UUID = UUID(), name: String, directory: String, createdAt: Date) {
        self.id = id
        self.name = name
        self.directory = directory
        self.createdAt = createdAt
    }
}
