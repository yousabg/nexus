import Foundation

/// On-disk size of each project's workspace folder — answers "which workspace
/// is taking up the most storage." Uses `du -sk` (true footprint, build
/// artifacts and node_modules included, since that's what actually eats disk).
///
/// `du` on a big tree can take a couple seconds, so scans run off the main
/// thread and results are cached; the Metrics window scans on open and on
/// manual refresh, never on a timer.
enum WorkspaceSizer {
    struct Size: Identifiable {
        let projectID: UUID
        let name: String
        let bytes: Int64
        var id: UUID { projectID }
    }

    private static var cache: [Size] = []
    private static let lock = NSLock()

    /// Last scan's results (empty until the first scan completes).
    static func cached() -> [Size] {
        lock.lock(); defer { lock.unlock() }
        return cache
    }

    /// Scans each project's directory off the main thread and calls back on the
    /// main queue with sizes (largest first). `projects` is a value snapshot
    /// taken on the main actor.
    static func scan(_ projects: [(id: UUID, name: String, path: String)], completion: @escaping ([Size]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let sizes = projects.compactMap { p -> Size? in
                guard let bytes = du(p.path) else { return nil }
                return Size(projectID: p.id, name: p.name, bytes: bytes)
            }.sorted { $0.bytes > $1.bytes }
            lock.lock(); cache = sizes; lock.unlock()
            DispatchQueue.main.async { completion(sizes) }
        }
    }

    /// `du -sk <path>` → bytes, or nil if the path is gone / du fails.
    private static func du(_ path: String) -> Int64? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        proc.arguments = ["-sk", path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let out = String(decoding: data, as: UTF8.self)
        // "<kilobytes>\t<path>"
        guard let field = out.split(whereSeparator: { $0 == "\t" || $0 == " " }).first,
              let kb = Int64(field) else { return nil }
        return kb * 1024
    }
}
