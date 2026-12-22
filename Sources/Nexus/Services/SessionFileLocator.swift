import Foundation

/// Checks whether a backend session actually exists on disk, so we can avoid
/// `--resume <id>` on a session that was never persisted (e.g. started but never
/// messaged before an app restart), which otherwise shows "No conversation
/// found" and, in interactive mode, does not exit.
enum SessionFileLocator {
    /// Claude writes `~/.claude/projects/<encoded-cwd>/<id>.jsonl`. The encoding
    /// isn't worth reproducing exactly, so we look for `<id>.jsonl` in any
    /// project subdirectory.
    static func claudeSessionExists(_ id: UUID) -> Bool {
        let fm = FileManager.default
        let projects = fm.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)
        let filename = id.uuidString.lowercased() + ".jsonl"
        guard let dirs = try? fm.contentsOfDirectory(
            at: projects, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return false }
        for dir in dirs where fm.fileExists(atPath: dir.appendingPathComponent(filename).path) {
            return true
        }
        return false
    }
}
