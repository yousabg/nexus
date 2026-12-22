import Foundation

/// An extra MCP server the user has made available, switched on per agent.
struct OptionalMCPServer: Identifiable, Equatable {
    let id: String
    var summary: String
    var command: String?
    var args: [String]
    var env: [String: String]
    var url: String?
}

/// Reads `mcp-servers.json` in Nexus's Application Support folder. It uses the
/// familiar `mcpServers` shape, plus an optional `description`:
///
///     { "mcpServers": {
///         "blender": { "command": "uvx", "args": ["blender-mcp"],
///                      "description": "Needs Blender open" },
///         "example":  { "url": "https://example.com/mcp" },
///         "designer": { "command": "npx", "args": ["-y", "some-mcp"],
///                       "env": { "API_TOKEN": "${DESIGNER_TOKEN}" } } } }
///
/// `${NAME}` is filled in from Settings → Keys, so tokens stay out of the file.
enum OptionalMCPCatalog {
    static var fileURL: URL { AppSupport.directory.appendingPathComponent("mcp-servers.json") }

    /// Names Nexus uses itself.
    private static let reserved: Set<String> = ["nexus", "browser"]

    static func all() -> [OptionalMCPServer] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [OptionalMCPServer] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any] else { return [] }
        return servers.compactMap { id, value -> OptionalMCPServer? in
            guard isValid(id: id), let spec = value as? [String: Any] else { return nil }
            let command = spec["command"] as? String
            let url = spec["url"] as? String
            guard command?.isEmpty == false || url?.isEmpty == false else { return nil }
            return OptionalMCPServer(
                id: id, summary: spec["description"] as? String ?? "",
                command: command, args: spec["args"] as? [String] ?? [],
                env: spec["env"] as? [String: String] ?? [:], url: url
            )
        }
        .sorted { $0.id < $1.id }
    }

    /// Ids end up in CLI arguments and dotted config keys, so keep them plain.
    static func isValid(id: String) -> Bool {
        !id.isEmpty && !reserved.contains(id.lowercased())
            && id.unicodeScalars.allSatisfy {
                ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
            }
    }

    /// Matches a name an agent typed ("Blender", "my server") to a real id.
    static func resolve(_ name: String, in servers: [OptionalMCPServer]) -> String? {
        func key(_ s: String) -> String { String(s.lowercased().filter { !" _-".contains($0) }) }
        return servers.first { key($0.id) == key(name) }?.id
    }

    static func expand(_ env: [String: String], secrets: [String: String]) -> [String: String] {
        env.mapValues { value in
            guard value.hasPrefix("${"), value.hasSuffix("}") else { return value }
            return secrets[String(value.dropFirst(2).dropLast())] ?? ""
        }
    }

    static func command(_ raw: String) -> String {
        let path = (raw as NSString).expandingTildeInPath
        return path.contains("/") ? path : ExecutableLocator.resolve(path)
    }

    /// Creates an empty catalog the first time the user opens it.
    static func ensureFile() -> URL {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try? Data("{\n  \"mcpServers\": {}\n}\n".utf8).write(to: fileURL, options: .atomic)
        }
        return fileURL
    }
}
