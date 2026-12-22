import AppKit
import SwiftUI

/// Modal for creating a project: name it and pick the parent directory. Creates
/// `<parent>/<name>/` and opens a first session in it.
struct NewProjectSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var parent: URL = Preferences.defaultWorkspaceURL

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("NEW PROJECT")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .tracking(2)
                .foregroundStyle(Theme.textPrimary)

            field("Name") {
                TextField("my-project", text: $name)
                    .textFieldStyle(ThemedTextFieldStyle())
            }

            field("Create in") {
                HStack {
                    Text(cleanName.isEmpty ? parent.path : parent.appendingPathComponent(cleanName).path)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer()
                    Button("Choose", action: chooseParent).buttonStyle(GhostButtonStyle())
                }
                .padding(8)
                .themedPanel(Theme.background)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(GhostButtonStyle())
                Button("Create") { create() }.buttonStyle(AccentButtonStyle())
                    .disabled(cleanName.isEmpty)
                    .opacity(cleanName.isEmpty ? 0.5 : 1)
            }
        }
        .padding(22)
        .frame(width: 440)
        .background(Theme.panel)
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased()).font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
            content()
        }
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = parent
        if panel.runModal() == .OK, let url = panel.url { parent = url }
    }

    private func create() {
        guard let project = appState.createProject(name: cleanName, parentDirectory: parent) else { return }
        dismiss()
        appState.newSessionProject = project
    }
}
