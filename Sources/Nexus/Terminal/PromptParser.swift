import Foundation

/// Extracts an interactive selection prompt (question + numbered options) from a
/// terminal screen, so the mobile app can present it as tappable buttons and
/// drive the agent's menu remotely.
///
/// Both Claude and Codex render selection menus as a run of numbered options
/// with a cursor marker (❯) on the current choice. The cursor requirement is
/// what distinguishes a live menu from prose that merely contains a numbered list.
enum PromptParser {
    struct SelectPrompt: Equatable {
        let question: String
        let options: [String]
        let cursorIndex: Int   // 0-based option the ❯ currently points at
    }

    private static let trimSet = CharacterSet(charactersIn: " \t│╭╮╰╯─┃┏┓┗┛━┌┐└┘|▐▌")

    static func parse(_ screen: String) -> SelectPrompt? {
        let cleaned = screen.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: trimSet) }

        var result: SelectPrompt?
        var i = 0
        while i < cleaned.count {
            guard let first = option(cleaned[i]), first.number == 1 else { i += 1; continue }

            var options: [String] = []
            var cursorIndex: Int?
            var j = i
            var expect = 1
            while j < cleaned.count, let o = option(cleaned[j]), o.number == expect {
                if o.cursor, cursorIndex == nil { cursorIndex = options.count }
                options.append(o.label)
                expect += 1
                j += 1
            }

            if options.count >= 2, let cursor = cursorIndex {
                var question = ""
                var k = i - 1
                while k >= 0 {
                    if !cleaned[k].isEmpty, option(cleaned[k]) == nil { question = cleaned[k]; break }
                    k -= 1
                }
                result = SelectPrompt(question: question, options: options, cursorIndex: cursor)
            }
            i = j
        }
        return result
    }

    /// Parses one line as `[❯] <n>. <label>`; nil if it isn't an option line.
    private static func option(_ line: String) -> (cursor: Bool, number: Int, label: String)? {
        var s = Substring(line)
        var cursor = false
        if let f = s.first, f == "❯" || f == "›" || f == "▶" || f == ">" {
            cursor = true
            s = s.dropFirst()
        }
        s = s.drop(while: { $0 == " " })
        let digits = s.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, let number = Int(digits) else { return nil }
        s = s.dropFirst(digits.count)
        guard s.first == "." else { return nil }
        s = s.dropFirst()
        guard s.first == " " else { return nil }
        let label = s.drop(while: { $0 == " " }).trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return nil }
        return (cursor, number, label)
    }
}
