import Foundation

/// Finds a CLI executable on this machine.
///
/// GUI apps launched from Finder inherit a minimal `PATH`, so we can't rely on
/// a bare name being found. We probe the common install locations and fall back
/// to the bare name (resolved later by the login shell) if none match.
enum ExecutableLocator {
    static func resolve(_ name: String) -> String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)",
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return name
    }
}
