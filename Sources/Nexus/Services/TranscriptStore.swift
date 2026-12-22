import Foundation

/// Locates and parses agent session transcripts (Claude/Codex) into a simple
/// role/text message list for the mobile chat UI. The mobile app renders these
/// as chat bubbles instead of replaying the raw terminal (whose full-screen TUI
/// is sized for the Mac's width and looks broken on a phone).
enum TranscriptStore {
    /// A parsed chat message, ready to serialize to the phone.
    struct Message {
        let role: String    // "user" | "assistant" | "tool"
        let text: String
        let tool: String?   // tool name when role == "tool"

        var dict: [String: Any] {
            var d: [String: Any] = ["role": role, "text": text]
            if let tool { d["tool"] = tool }
            return d
        }
    }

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

    // MARK: Tailing

    /// Reads complete new lines starting at `offset` and returns the parsed
    /// messages plus the new byte offset (advanced only past complete lines, so
    /// a half-written trailing line is re-read next time).
    static func read(url: URL, agent: AgentKind, projectDir: URL, from offset: UInt64) -> (messages: [Message], newOffset: UInt64) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ([], offset) }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: offset) } catch { return ([], offset) }
        let data = handle.readDataToEndOfFile()
        guard !data.isEmpty, let lastNL = data.lastIndex(of: 0x0A) else { return ([], offset) }

        let consumed = lastNL - data.startIndex + 1
        let chunk = data.prefix(consumed)
        let newOffset = offset + UInt64(consumed)

        var out: [Message] = []
        for line in String(decoding: chunk, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let parsed: [Message]
            switch agent {
            case .claude: parsed = parseClaude(obj)
            case .codex:  parsed = parseCodex(obj)
            case .terminal: parsed = []
            }
            // Surface referenced image files as image bubbles. "userImage" (from
            // a user turn) renders on the sender's side; "image" (agent) on the
            // other. For user turns we also strip our "(Attached image: …)"
            // plumbing from the displayed text.
            for m in parsed {
                if m.role == "tool" { out.append(m); continue }
                let paths = imagePaths(in: m.text, projectDir: projectDir)
                let display = m.role == "user" ? stripImageRefs(m.text, paths) : m.text
                if !display.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    out.append(Message(role: m.role, text: display, tool: nil))
                }
                for path in paths {
                    out.append(Message(role: m.role == "user" ? "userImage" : "image", text: path, tool: nil))
                }
            }
        }
        return (out, newOffset)
    }

    /// Removes the image-attachment plumbing we inject so the chat shows just the
    /// caption (or nothing) alongside the rendered image.
    private static func stripImageRefs(_ text: String, _ paths: [String]) -> String {
        var t = text
        for p in paths {
            t = t.replacingOccurrences(of: "(Attached image: \(p))", with: "")
            t = t.replacingOccurrences(of: "Please look at this image I attached: \(p)", with: "")
            t = t.replacingOccurrences(of: p, with: "")
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "heic"]

    /// Finds image file paths mentioned in text that actually exist on disk,
    /// resolving relative paths against the project directory.
    static func imagePaths(in text: String, projectDir: URL) -> [String] {
        guard text.contains(".") else { return [] }
        let fm = FileManager.default
        var found: [String] = []
        // Tokenize on whitespace and common delimiters that wrap paths.
        let tokens = text.components(separatedBy: CharacterSet(charactersIn: " \t\n\r\"'`()[]<>,"))
        for raw in tokens {
            let token = raw.hasPrefix("@") ? String(raw.dropFirst()) : raw
            guard let ext = token.split(separator: ".").last.map({ $0.lowercased() }),
                  imageExtensions.contains(ext) else { continue }
            let candidate = token.hasPrefix("/")
                ? URL(fileURLWithPath: token)
                : projectDir.appendingPathComponent(token)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue {
                if !found.contains(candidate.path) { found.append(candidate.path) }
            }
        }
        return found
    }

    // MARK: Claude JSONL

    private static func parseClaude(_ obj: [String: Any]) -> [Message] {
        guard let type = obj["type"] as? String else { return [] }
        if obj["isSidechain"] as? Bool == true { return [] }
        let message = obj["message"] as? [String: Any]

        switch type {
        case "user":
            let text: String
            if let s = message?["content"] as? String {
                text = s
            } else if let arr = message?["content"] as? [[String: Any]] {
                // Text blocks only — skip tool_result-only turns (not human input).
                text = arr.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }
                    .joined(separator: "\n")
            } else { text = "" }
            let clean = cleanUserText(text)
            return clean.isEmpty ? [] : [Message(role: "user", text: clean, tool: nil)]

        case "assistant":
            guard let arr = message?["content"] as? [[String: Any]] else { return [] }
            var out: [Message] = []
            for b in arr {
                switch b["type"] as? String {
                case "text":
                    if let s = (b["text"] as? String), !s.isEmpty {
                        out.append(Message(role: "assistant", text: s, tool: nil))
                    }
                case "tool_use":
                    if let name = b["name"] as? String {
                        if name == "AskUserQuestion", let input = b["input"] as? [String: Any] {
                            // Render the actual question + options (not a bare chip).
                            out.append(Message(role: "assistant", text: formatAsk(input), tool: nil))
                        } else {
                            out.append(Message(role: "tool", text: toolSummary(name, b["input"] as? [String: Any]), tool: name))
                        }
                    }
                default: break
                }
            }
            return out

        default:
            return []
        }
    }

    /// Trim noise that isn't a real human message (command wrappers, reminders).
    private static func cleanUserText(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "" }
        if t.hasPrefix("<command-") || t.hasPrefix("<local-command") { return "" }
        if t.hasPrefix("Caveat:") { return "" }
        if t.hasPrefix("[Request interrupted") { return "" }   // system noise, not a real message

        // Claude Code writes its OWN slash-commands into the transcript as plain
        // user messages — auto-compact (which fires on any long session) logs a bare
        // "/compact". Rendering that as a chat bubble makes it look like the user
        // typed it. Match only a lone lowercase command token, so real messages that
        // merely start with "/" (file paths like /Users/…) still come through.
        if t.range(of: "^/[a-z][a-z0-9:_-]*$", options: .regularExpression) != nil { return "" }

        // The post-compaction summary is injected as a user message; it's machinery,
        // not something the user said.
        if t.hasPrefix("This session is being continued from a previous conversation") { return "" }
        return t
    }

    /// Formats an AskUserQuestion tool call as readable markdown (header,
    /// question, and each option with its description).
    private static func formatAsk(_ input: [String: Any]) -> String {
        guard let questions = input["questions"] as? [[String: Any]] else { return "Asked a question." }
        return questions.map { q in
            var s = ""
            if let header = q["header"] as? String, !header.isEmpty { s += "**\(header)** — " }
            s += q["question"] as? String ?? ""
            for o in (q["options"] as? [[String: Any]] ?? []) {
                let label = o["label"] as? String ?? ""
                let desc = o["description"] as? String ?? ""
                s += "\n- **\(label)**" + (desc.isEmpty ? "" : " — \(desc)")
            }
            return s
        }.joined(separator: "\n\n")
    }

    /// If the agent is currently blocked on a single-question AskUserQuestion
    /// (tool call present, no tool_result yet), returns it so the phone can show
    /// answerable buttons. Multi-question prompts are rendered in chat but not
    /// yet answerable remotely.
    static func pendingQuestion(url: URL) -> (question: String, options: [String])? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let start: UInt64 = end > 262_144 ? end - 262_144 : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return nil }

        var pending: (id: String, question: String, options: [String], count: Int)?
        var answered = Set<String>()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let msg = o["message"] as? [String: Any]
            if (o["type"] as? String) == "assistant", let arr = msg?["content"] as? [[String: Any]] {
                for b in arr where (b["type"] as? String) == "tool_use" && (b["name"] as? String) == "AskUserQuestion" {
                    if let id = b["id"] as? String, let input = b["input"] as? [String: Any],
                       let qs = input["questions"] as? [[String: Any]], let q0 = qs.first {
                        pending = (id, q0["question"] as? String ?? "",
                                   (q0["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String },
                                   qs.count)
                    }
                }
            }
            if (o["type"] as? String) == "user", let arr = msg?["content"] as? [[String: Any]] {
                for b in arr where (b["type"] as? String) == "tool_result" {
                    if let id = b["tool_use_id"] as? String { answered.insert(id) }
                }
            }

            // Codex rollout shape. Interactive Codex renders this same question
            // as a numbered TUI menu, so the existing remoteChoose digit path can
            // answer it once Nexus exposes the structured options here.
            let payload = (o["payload"] as? [String: Any]) ?? o
            let payloadType = payload["type"] as? String
            if (payloadType == "function_call" || payloadType == "custom_tool_call"),
               (payload["name"] as? String) == "request_user_input",
               let id = payload["call_id"] as? String ?? payload["id"] as? String,
               let input = codexToolInput(payload),
               let qs = input["questions"] as? [[String: Any]], let q0 = qs.first {
                pending = (id, q0["question"] as? String ?? "",
                           (q0["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String },
                           qs.count)
            }
            if payloadType == "function_call_output" || payloadType == "custom_tool_call_output",
               let id = payload["call_id"] as? String {
                answered.insert(id)
            }
        }
        if let p = pending, p.count == 1, !answered.contains(p.id) { return (p.question, p.options) }
        return nil
    }

    /// Short detail shown after the tool name chip (the name is rendered
    /// separately, so this returns just the argument).
    private static func toolSummary(_ name: String, _ input: [String: Any]?) -> String {
        switch name {
        case "Bash", "exec_command": return input?["command"] as? String ?? input?["cmd"] as? String ?? ""
        case "Read", "Edit", "Write": return (input?["file_path"] as? String).map { ($0 as NSString).lastPathComponent } ?? ""
        default:
            for key in ["target", "to", "path", "file_path", "query", "q", "name"] {
                if let value = input?[key] as? String { return value }
            }
            return ""
        }
    }

    // MARK: Codex JSONL (rollout)

    private static func parseCodex(_ obj: [String: Any]) -> [Message] {
        let payload = (obj["payload"] as? [String: Any]) ?? obj
        let type = payload["type"] as? String

        // Rollouts use function_call for regular/MCP tools and custom_tool_call
        // for Codex-native tools such as exec. Their matching *_output records
        // are deliberately hidden to avoid a second noisy chip per call.
        if type == "function_call" || type == "custom_tool_call" {
            guard let baseName = payload["name"] as? String else { return [] }
            let namespace = payload["namespace"] as? String
            let name = namespace.map { "\($0)__\(baseName)" } ?? baseName
            let input = codexToolInput(payload)
            let summary = toolSummary(baseName, input)
            let raw = payload["input"] as? String
            let detail = summary.isEmpty ? compactToolInput(raw) : summary
            return [Message(role: "tool", text: detail, tool: name)]
        }

        guard type == "message" || obj["type"] as? String == "message" else {
            return []
        }
        let role = (payload["role"] as? String) ?? "assistant"
        guard role == "user" || role == "assistant" else { return [] }
        let text: String
        if let s = payload["content"] as? String {
            text = s
        } else if let arr = payload["content"] as? [[String: Any]] {
            text = arr.compactMap { $0["text"] as? String }.joined(separator: "\n")
        } else { text = "" }
        let clean = role == "user" ? cleanUserText(text) : text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? [] : [Message(role: role == "user" ? "user" : "assistant", text: clean, tool: nil)]
    }

    private static func codexToolInput(_ payload: [String: Any]) -> [String: Any]? {
        if let input = payload["input"] as? [String: Any] { return input }
        for key in ["arguments", "input"] {
            guard let raw = payload[key] as? String,
                  let data = raw.data(using: .utf8),
                  let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            return input
        }
        return nil
    }

    private static func compactToolInput(_ raw: String?) -> String {
        guard let first = raw?.split(whereSeparator: \.isNewline).first else { return "" }
        let line = first.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.count > 180 ? String(line.prefix(177)) + "..." : line
    }
}
