import Foundation

/// Discovers the session id Codex assigns to a freshly launched session.
///
/// Codex (unlike Claude) picks its own id, writing it into a rollout file named
/// `rollout-<timestamp>-<uuid>.jsonl` under `~/.codex/sessions/`. We poll for
/// the newest such file created after launch and pull the UUID out of its name.
enum CodexSessionCapturer {
    private static let lock = NSLock()
    private static var claimedIDs = Set<UUID>()
    private static var sessionsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true)
    }

    private static let uuidPattern = try! NSRegularExpression(
        pattern: "([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\\.jsonl$"
    )

    /// Returns the UUID of the newest rollout file created at/after `launchedAt`,
    /// or nil if none exists yet. Codex writes this file lazily (on the first
    /// message), so callers poll this until it returns a value.
    static func sessionID(after launchedAt: Date, in workingDirectory: URL) -> UUID? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: sessionsRoot,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        lock.lock()
        let alreadyClaimed = claimedIDs
        lock.unlock()

        var best: (date: Date, id: UUID)?
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard
                let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                created >= launchedAt.addingTimeInterval(-2), // small clock slack
                let id = extractUUID(from: url.lastPathComponent), !alreadyClaimed.contains(id),
                rolloutDirectory(url) == workingDirectory.standardizedFileURL.path
            else { continue }
            if best == nil || created > best!.date {
                best = (created, id)
            }
        }
        if let id = best?.id {
            lock.lock(); claimedIDs.insert(id); lock.unlock()
            return id
        }
        return nil
    }

    /// The first rollout record is session_meta and includes the exact cwd. This
    /// prevents a Codex launched elsewhere at the same time from being attached
    /// to the wrong Nexus session.
    private static func rolloutDirectory(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: 64 * 1024)
        guard let line = String(decoding: data, as: UTF8.self).split(separator: "\n").first,
              let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let payload = obj["payload"] as? [String: Any],
              let cwd = payload["cwd"] as? String else { return nil }
        return URL(fileURLWithPath: cwd).standardizedFileURL.path
    }

    private static func extractUUID(from filename: String) -> UUID? {
        let range = NSRange(filename.startIndex..., in: filename)
        guard
            let match = uuidPattern.firstMatch(in: filename, range: range),
            let uuidRange = Range(match.range(at: 1), in: filename)
        else { return nil }
        return UUID(uuidString: String(filename[uuidRange]))
    }
}
