import SwiftUI

/// Lightweight block-level markdown renderer for agent messages: headers, fenced
/// code, bullet/numbered lists, block quotes, and inline bold/italic/`code`.
/// Covers the markdown agents actually emit without pulling in a dependency.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(Self.parse(text).enumerated()), id: \.offset) { _, block in
                block.view
            }
        }
    }

    // MARK: Blocks

    enum Block {
        case heading(level: Int, text: String)
        case code(String)
        case bullet(String)
        case numbered(String, String)
        case quote(String)
        case paragraph(String)

        @ViewBuilder var view: some View {
            switch self {
            case .heading(let level, let text):
                MarkdownText.inline(text)
                    .font(.system(size: [22, 20, 18, 16, 15, 15][min(level - 1, 5)], weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
            case .code(let code):
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(10)
                }
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
            case .bullet(let text):
                HStack(alignment: .top, spacing: 8) {
                    Text("•").foregroundStyle(Theme.accent)
                    MarkdownText.inline(text)
                }
            case .numbered(let n, let text):
                HStack(alignment: .top, spacing: 8) {
                    Text("\(n).").foregroundStyle(Theme.accent).monospacedDigit()
                    MarkdownText.inline(text)
                }
            case .quote(let text):
                HStack(spacing: 8) {
                    Rectangle().fill(Theme.accent.opacity(0.5)).frame(width: 3)
                    MarkdownText.inline(text).foregroundStyle(Theme.textSecondary).italic()
                }
            case .paragraph(let text):
                MarkdownText.inline(text)
            }
        }
    }

    /// Inline markdown (bold/italic/code/links) within a single block.
    private static func inline(_ text: String) -> Text {
        let attributed = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
        return Text(attributed).font(.system(size: 15)).foregroundStyle(Theme.textPrimary)
    }

    // MARK: Parsing

    static func parse(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String] = []
        var inCode = false

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph.removeAll()
            }
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCode { blocks.append(.code(code.joined(separator: "\n"))); code.removeAll() }
                else { flushParagraph() }
                inCode.toggle()
                continue
            }
            if inCode { code.append(line); continue }

            if trimmed.isEmpty { flushParagraph(); continue }

            if let hashes = trimmed.firstMatch(of: /^(#{1,6})\s+(.*)/) {
                flushParagraph()
                blocks.append(.heading(level: hashes.1.count, text: String(hashes.2)))
            } else if let m = trimmed.firstMatch(of: /^[-*+]\s+(.*)/) {
                flushParagraph()
                blocks.append(.bullet(String(m.1)))
            } else if let m = trimmed.firstMatch(of: /^(\d+)\.\s+(.*)/) {
                flushParagraph()
                blocks.append(.numbered(String(m.1), String(m.2)))
            } else if let m = trimmed.firstMatch(of: /^>\s?(.*)/) {
                flushParagraph()
                blocks.append(.quote(String(m.1)))
            } else {
                paragraph.append(line)
            }
        }
        if inCode, !code.isEmpty { blocks.append(.code(code.joined(separator: "\n"))) }
        flushParagraph()
        return blocks
    }
}
