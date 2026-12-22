import Foundation

/// Which docked inspector panel is open beside the chat. Single-slot — one at
/// a time, swapped via the toolbar buttons — with one resizable divider
/// (`RootView`).
///
/// Only the two panels that genuinely belong next to the chat live here now.
/// The dashboard-style views (Metrics, Usage, Scheduled, Comms, Background)
/// are standalone windows opened from the Nexus menu (`NexusApp`), so several
/// can be open at once.
enum SidePanel: String, CaseIterable {
    case files, terminals

    /// Both are project-scoped (need a selected session's project).
    var needsProject: Bool { true }
}
