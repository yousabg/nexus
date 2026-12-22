import Foundation

/// Best-effort detection of an agent sitting on a permission/approval prompt,
/// so Nexus can notify the user that a session is blocked waiting on them.
///
/// Both CLIs render an approval prompt as a numbered choice list whose first
/// option approves ("1. Allow" / "1. Yes"). We require that option plus an
/// approval keyword to avoid firing on ordinary numbered output.
enum PermissionPromptDetector {
    private static let approveOptions = ["1. allow", "1. yes", "❯ 1. yes", "› 1. allow"]
    // Note: folder-trust prompts are auto-accepted elsewhere, so "trust" is not
    // treated as a permission prompt here.
    private static let keywords = ["allow", "approve", "proceed", "permission", "run tool", "run this"]

    static func isAwaitingApproval(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard approveOptions.contains(where: lower.contains) else { return false }
        return keywords.contains(where: lower.contains)
    }
}
