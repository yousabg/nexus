import SwiftUI
import WebKit

/// Renders a file: markdown is formatted, source code is syntax-highlighted
/// (via bundled marked.js + highlight.js), images are shown, and other text is
/// shown monospaced. Binary files show a "no preview" note.
struct FileViewer: NSViewRepresentable {
    let url: URL?

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.setValue(false, forKey: "drawsBackground") // transparent → our dark bg shows
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard let url else {
            webView.loadHTMLString(Self.wrap(body: "<div class='empty'>select a file</div>"), baseURL: Self.resourceBase)
            return
        }
        webView.loadHTMLString(html(for: url), baseURL: Self.resourceBase)
    }

    // MARK: HTML

    private func html(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()

        if Self.imageExts.contains(ext), let data = try? Data(contentsOf: url) {
            let mime = ext == "svg" ? "image/svg+xml" : "image/\(ext == "jpg" ? "jpeg" : ext)"
            return Self.wrap(body: "<img src='data:\(mime);base64,\(data.base64EncodedString())'>")
        }

        guard let data = try? Data(contentsOf: url), data.count < 2_000_000,
              let text = String(data: data, encoding: .utf8) else {
            return Self.wrap(body: "<div class='empty'>no preview available</div>")
        }

        let json = (try? String(data: JSONEncoder().encode(text), encoding: .utf8)) ?? "\"\""
        let mode = ext == "md" || ext == "markdown" ? "md" : "code"
        let lang = Self.language(for: ext)
        return Self.wrap(body: "<div id='out'></div>", script: """
            const raw = \(json), mode = "\(mode)", lang = "\(lang)";
            const out = document.getElementById('out');
            if (mode === 'md') {
              out.innerHTML = marked.parse(raw);
              out.querySelectorAll('pre code').forEach(b => hljs.highlightElement(b));
            } else {
              const pre = document.createElement('pre'), code = document.createElement('code');
              if (lang) code.className = 'language-' + lang;
              code.textContent = raw; pre.appendChild(code); out.appendChild(pre);
              hljs.highlightElement(code);
            }
        """)
    }

    private static func wrap(body: String, script: String = "") -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <link rel="stylesheet" href="highlight-github-dark.min.css">
        <style>
          html,body{background:#0A0E16;color:#E6EDF6;margin:0}
          body{padding:16px;font:13px/1.55 -apple-system,BlinkMacSystemFont,sans-serif}
          .empty{color:#566276;font-family:ui-monospace,Menlo,monospace;padding:24px}
          pre{background:#0D121C;border:1px solid #1E2838;border-radius:6px;padding:12px;overflow-x:auto}
          code{font-family:ui-monospace,Menlo,monospace;font-size:12px}
          :not(pre)>code{background:#141B29;padding:1px 5px;border-radius:3px}
          h1,h2,h3,h4{color:#E6EDF6;border-bottom:1px solid #1E2838;padding-bottom:4px}
          a{color:#2DD4BF}
          table{border-collapse:collapse}td,th{border:1px solid #1E2838;padding:4px 10px}
          blockquote{border-left:3px solid #2DD4BF;margin:0;padding-left:12px;color:#8B98AD}
          img{max-width:100%}hr{border:none;border-top:1px solid #1E2838}
        </style>
        <script src="marked.min.js"></script><script src="highlight.min.js"></script>
        </head><body>\(body)<script>\(script)</script></body></html>
        """
    }

    private static var resourceBase: URL? { Bundle.main.resourceURL }

    private static let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "svg", "webp", "bmp"]

    private static func language(for ext: String) -> String {
        let map: [String: String] = [
            "swift": "swift", "js": "javascript", "jsx": "javascript", "ts": "typescript", "tsx": "typescript",
            "py": "python", "rb": "ruby", "go": "go", "rs": "rust", "java": "java", "kt": "kotlin",
            "c": "c", "h": "c", "cpp": "cpp", "hpp": "cpp", "cs": "csharp", "php": "php",
            "html": "html", "css": "css", "scss": "scss", "json": "json", "yaml": "yaml", "yml": "yaml",
            "sh": "bash", "bash": "bash", "zsh": "bash", "sql": "sql", "toml": "ini", "xml": "xml",
        ]
        return map[ext] ?? ""
    }
}
