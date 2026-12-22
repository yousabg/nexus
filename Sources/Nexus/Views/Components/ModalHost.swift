import SwiftUI

/// Renders the app's current modal over a dimmed backdrop, centered. Hosted once
/// at the window root so modals aren't clipped by the sidebar/list.
struct ModalHost: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if let modal = appState.activeModal {
            ZStack {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .onTapGesture { close() }
                panel(for: modal)
                    .frame(width: 380)
                    .themedPanel(Theme.panel)
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
            }
        }
    }

    @ViewBuilder private func panel(for modal: AppModal) -> some View {
        switch modal {
        case .renameProject(let project):
            RenameModal(heading: "RENAME PROJECT", initial: project.name) {
                appState.renameProject(project, to: $0); close()
            } onCancel: { close() }
        case .renameSession(let session):
            RenameModal(heading: "RENAME SESSION", initial: session.title) {
                appState.renameSession(session, to: $0); close()
            } onCancel: { close() }
        case .deleteProject(let project):
            ConfirmModal(
                heading: "DELETE PROJECT",
                message: "Delete “\(project.name)” and its \(appState.sessions(in: project).count) session(s) from Nexus. Your files on disk are not deleted.",
                confirmTitle: "Delete"
            ) { appState.deleteProject(project); close() } onCancel: { close() }
        case .deleteSession(let session):
            ConfirmModal(
                heading: "DELETE SESSION",
                message: "Delete “\(session.title)” and stop its process. Its conversation history stays on disk.",
                confirmTitle: "Delete"
            ) { appState.closeSession(session); close() } onCancel: { close() }
        }
    }

    private func close() { appState.activeModal = nil }
}

/// Themed rename dialog with a text field.
private struct RenameModal: View {
    let heading: String
    let initial: String
    let onDone: (String) -> Void
    let onCancel: () -> Void

    @State private var text: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(heading)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .tracking(2)
                .foregroundStyle(Theme.textPrimary)
            TextField("Name", text: $text)
                .textFieldStyle(ThemedTextFieldStyle())
                .onSubmit { onDone(text) }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(GhostButtonStyle())
                Button("Rename") { onDone(text) }.buttonStyle(AccentButtonStyle())
            }
        }
        .padding(20)
        .onAppear { text = initial }
    }
}

/// Themed destructive confirmation.
private struct ConfirmModal: View {
    let heading: String
    let message: String
    let confirmTitle: String
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(heading)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .tracking(2)
                .foregroundStyle(Theme.danger)
            Text(message)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(GhostButtonStyle())
                Button(confirmTitle, action: onConfirm).buttonStyle(GhostButtonStyle(destructive: true))
            }
        }
        .padding(20)
    }
}
