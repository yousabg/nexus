import SwiftUI

/// A lazily-expanding node in the project file tree.
final class FileNode: Identifiable {
    let url: URL
    let isDirectory: Bool
    var id: URL { url }

    init(_ url: URL) {
        self.url = url
        self.isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    private static let skip: Set<String> = [
        "node_modules", ".git", ".build", "build", "DerivedData", ".next", "dist", ".venv",
    ]

    lazy var children: [FileNode]? = {
        guard isDirectory else { return nil }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return items
            .filter { !FileNode.skip.contains($0.lastPathComponent) }
            .map { FileNode($0) }
            .sorted { a, b in
                a.isDirectory != b.isDirectory
                    ? a.isDirectory
                    : a.url.lastPathComponent.localizedCaseInsensitiveCompare(b.url.lastPathComponent) == .orderedAscending
            }
    }()
}

/// Project file browser: a tree on the left, a rendered viewer on the right.
struct FilesPanel: View {
    let project: Project
    @State private var selected: URL?
    @State private var root: FileNode?

    var body: some View {
        HStack(spacing: 0) {
            tree.frame(width: 210)
            Rectangle().fill(Theme.stroke).frame(width: 1)
            FileViewer(url: selected)
                .frame(maxWidth: .infinity)
                .background(Theme.background)
        }
        .background(Theme.panel)
        .onAppear { if root == nil { root = FileNode(project.directoryURL) } }
    }

    private var tree: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").font(.system(size: 9)).foregroundStyle(Theme.accent)
                Text("FILES · \(project.name)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button { root = FileNode(project.directoryURL) } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 10))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.textSecondary).help("Refresh")
            }
            .padding(.horizontal, 12)
            .padding(.top, 26)
            .padding(.bottom, 10)

            Rectangle().fill(Theme.stroke).frame(height: 1)

            List {
                if let children = root?.children {
                    OutlineGroup(children, children: \.children) { node in
                        row(node)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(Theme.panel)
        }
    }

    private func row(_ node: FileNode) -> some View {
        HStack(spacing: 6) {
            Image(systemName: node.isDirectory ? "folder.fill" : icon(for: node.url))
                .font(.system(size: 10))
                .foregroundStyle(node.isDirectory ? Theme.accent.opacity(0.8) : Theme.textDim)
                .frame(width: 14)
            Text(node.url.lastPathComponent)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(selected == node.url ? Theme.accentBright : Theme.textPrimary)
                .lineLimit(1)
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onTapGesture { if !node.isDirectory { selected = node.url } }
    }

    private func icon(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "md", "markdown": return "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "svg", "webp": return "photo"
        case "json", "yaml", "yml", "toml": return "curlybraces"
        default: return "doc.text"
        }
    }
}
