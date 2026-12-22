import Foundation

/// Small shell helpers shared across the app.
enum Shell {
    /// Wraps a string in single quotes for safe use in a shell command line.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
