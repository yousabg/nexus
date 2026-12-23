import Foundation

/// Locates agent session transcripts (Claude/Codex) and reads Codex's working state.
enum TranscriptStore {
    // MARK: Locating the transcript file

    static func claudeURL(_ id: UUID) -> URL? {
        let fm = FileManager.default
        let projects = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects", isDirectory: true)
        let filename = id.uuidString.lowercased() + ".jsonl"
        guard let dirs = try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        for dir in dirs {
            let f = dir.appendingPathComponent(filename)
            if fm.fileExists(atPath: f.path) { return f }
        }
        return nil
    }

    static func codexURL(_ id: UUID) -> URL? {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions", isDirectory: true)
        let needle = id.uuidString.lowercased()
        guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return nil }
        for case let u as URL in en where u.pathExtension == "jsonl" && u.lastPathComponent.lowercased().contains(needle) {
            return u
        }
        return nil
    }

    /// Latest explicit Codex turn state from the rollout tail. nil means the
    /// transcript is unavailable or predates task lifecycle events.
    static func codexIsWorking(_ id: UUID) -> Bool? {
        guard let url = codexURL(id), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let start: UInt64 = end > 131_072 ? end - 131_072 : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return nil }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").reversed() {
            guard line.contains("task_started") || line.contains("task_complete") || line.contains("turn_aborted"),
                  let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any],
                  let type = payload["type"] as? String else { continue }
            if type == "task_started" { return true }
            if type == "task_complete" || type == "turn_aborted" { return false }
        }
        return nil
    }
}
