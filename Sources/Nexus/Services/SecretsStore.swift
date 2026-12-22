import Foundation

/// Named secrets (API keys), stored in an owner-only (chmod 600) file under
/// Application Support. They're injected into sessions as environment variables
/// so agents reference them by name (`$OPENAI_API_KEY`) — the raw value never
/// enters a chat or a git repo, and the file is readable only by this user
/// (and encrypted at rest by FileVault).
enum SecretsStore {
    private static var url: URL { AppSupport.directory.appendingPathComponent("secrets.json") }

    static func all() -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return dict
    }

    static func names() -> [String] { Array(all().keys).sorted() }

    static func set(_ name: String, value: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var dict = all()
        dict[clean] = value
        save(dict)
    }

    static func delete(_ name: String) {
        var dict = all()
        dict[name] = nil
        save(dict)
    }

    private static func save(_ dict: [String: String]) {
        guard let data = try? JSONEncoder().encode(dict) else { return }
        // Create it private; `.atomic` alone would leave it readable for a moment.
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? data.write(to: url, options: .atomic)
        // Restrict to owner read/write only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
