import Foundation

/// Copies only auth-relevant files from the user's real Chrome profile into a
/// Nexus-owned automation profile, so agents' browser tool sees "already
/// logged in" without ever touching saved passwords, payment info, browsing
/// history, or extensions.
///
/// Deliberately narrow: cookies + storage carry a logged-in session; the rest
/// of a Chrome profile either doesn't matter for that (Cache, History,
/// Bookmarks) or is a meaningfully bigger trust surface to hand an agent
/// (Login Data's saved passwords, Web Data's saved payment methods,
/// Extensions).
enum ChromeProfileSync {
    /// Where the real Chrome keeps its profiles.
    private static var sourceRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
    }

    /// The synced copy the browser MCP server launches against.
    static var automationProfileRoot: URL {
        AppSupport.directory.appendingPathComponent("ChromeAutomationProfile", isDirectory: true)
    }

    private static let profileName = "Default"

    /// The profile the automation Chrome is pinned to (`--profile-directory`).
    /// Deliberately NOT `profileName`: the sync below overwrites `Default`'s
    /// cookies and storage on every launch, which would log agents out of
    /// anything the user signed in to inside the automation window.
    static let automationProfileName = "Profile 1"

    /// Items copied from the source profile, relative to `<root>/Default/`.
    /// Everything else — saved passwords (Login Data), payment/autofill (Web
    /// Data), History, Bookmarks, Extensions, and all caches — is
    /// deliberately left behind.
    private static let profileItems = [
        "Cookies", "Cookies-journal", "Cookies-wal", "Cookies-shm",
        "Local Storage", "Session Storage", "IndexedDB",
    ]

    /// Best-effort resync from the real Chrome profile. Synchronous — callers
    /// on the main actor should dispatch to a background queue, since the
    /// storage directories can be tens of MB. Silent on failure (Chrome not
    /// installed, profile missing, mid-write race): this must never be able
    /// to break app launch or a session.
    static func refresh() {
        let fm = FileManager.default
        let sourceDefault = sourceRoot.appendingPathComponent(profileName, isDirectory: true)
        guard fm.fileExists(atPath: sourceDefault.path) else { return }

        let destRoot = automationProfileRoot
        let destDefault = destRoot.appendingPathComponent(profileName, isDirectory: true)
        try? fm.createDirectory(at: destDefault, withIntermediateDirectories: true)

        // Top-level Local State — profile metadata Chromium expects at the root.
        copy(sourceRoot.appendingPathComponent("Local State"), to: destRoot.appendingPathComponent("Local State"))

        for item in profileItems {
            copy(sourceDefault.appendingPathComponent(item), to: destDefault.appendingPathComponent(item))
        }
    }

    /// Replaces the destination with a fresh copy of the source. No-op if the
    /// source doesn't exist (e.g. no `-wal` sidecar file at rest).
    private static func copy(_ source: URL, to destination: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return }
        // Copy to a sibling first and swap only on success. Deleting the
        // destination up front meant a failed copy (source unreadable, mid-write
        // race) left the automation profile with NO file — wiping its state.
        let staged = destination.deletingLastPathComponent()
            .appendingPathComponent(".nexus-sync-" + destination.lastPathComponent)
        try? fm.removeItem(at: staged)
        guard (try? fm.copyItem(at: source, to: staged)) != nil else { return }
        try? fm.removeItem(at: destination)
        if (try? fm.moveItem(at: staged, to: destination)) == nil { try? fm.removeItem(at: staged) }
    }
}
