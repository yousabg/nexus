import Foundation

/// The app's Application Support directory (`~/Library/Application Support/Nexus`).
enum AppSupport {
    static let directory: URL = {
        let fm = FileManager.default
        // NEXUS_DATA_DIR keeps tests and second copies away from the real data.
        let dir = ProcessInfo.processInfo.environment["NEXUS_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Nexus", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // Holds API keys, session records and the agents' control socket.
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }()
}
