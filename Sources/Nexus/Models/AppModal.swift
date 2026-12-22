import Foundation

/// A modal the app presents over everything (rename / delete confirmations),
/// driven from `AppState` so it can be hosted once at the window root.
enum AppModal: Identifiable {
    case renameProject(Project)
    case deleteProject(Project)
    case renameSession(TerminalSession)
    case deleteSession(TerminalSession)

    var id: String {
        switch self {
        case .renameProject(let p): return "rp-\(p.id)"
        case .deleteProject(let p): return "dp-\(p.id)"
        case .renameSession(let s): return "rs-\(s.id)"
        case .deleteSession(let s): return "ds-\(s.id)"
        }
    }
}
