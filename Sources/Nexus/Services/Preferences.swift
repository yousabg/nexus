import CoreGraphics
import Foundation

/// Lightweight user preferences backed by `UserDefaults`. Kept separate from
/// `AppState` (which owns projects/sessions) since these are app-wide knobs the
/// Settings window edits and low-level views read directly.
enum Preferences {
    static let scrollSensitivityKey = "scrollSensitivity"

    /// Default when the user hasn't set one. 0…1, higher = more sensitive.
    static let defaultScrollSensitivity = 0.6

    /// How reactive terminal scrolling feels (0 = calm, 1 = twitchy).
    static var scrollSensitivity: Double {
        get {
            let d = UserDefaults.standard
            guard d.object(forKey: scrollSensitivityKey) != nil else { return defaultScrollSensitivity }
            return min(1, max(0, d.double(forKey: scrollSensitivityKey)))
        }
        set { UserDefaults.standard.set(min(1, max(0, newValue)), forKey: scrollSensitivityKey) }
    }

    /// Trackpad "points" of finger travel required to emit one scroll notch.
    /// Derived from `scrollSensitivity`: calmer sensitivity needs more travel.
    /// 0 → 90 points (calm) … 1 → 20 points (very sensitive).
    static var scrollPointsPerNotch: CGFloat {
        20 + CGFloat(1 - scrollSensitivity) * 70
    }

    /// Default home for new projects: `~/Documents/NexusWorkspace` (created if
    /// absent). Shared by the New Project sheet and remote (iOS) project creation.
    static var defaultWorkspaceURL: URL {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents")
            .appendingPathComponent("NexusWorkspace")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let browserAutomationEnabledKey = "browserAutomationEnabled"
    static let browserAutomationHeadlessKey = "browserAutomationHeadless"
    static let browserUsesRealChromeKey = "browserUsesRealChrome"
    static let promptImproverAgentKey = "promptImproverAgent"

    static var promptImproverAgent: AgentKind {
        get { AgentKind(rawValue: UserDefaults.standard.string(forKey: promptImproverAgentKey) ?? "") ?? .claude }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: promptImproverAgentKey) }
    }

    /// Whether agents get a browser backed by your real Chrome. Off by
    /// default: it hands agents your signed-in sessions.
    static var browserAutomationEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: browserAutomationEnabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: browserAutomationEnabledKey) }
    }

    /// How agents reach a browser. ON (default): they drive the user's NORMAL
    /// Chrome from the shell with `playwright-cli attach --extension=chrome` —
    /// through the "Playwright Extension" installed in that Chrome, authorised
    /// by the `PLAYWRIGHT_MCP_EXTENSION_TOKEN` secret so no approval dialog
    /// appears (works unattended). No MCP server, no tool schemas in context,
    /// no separate automation window. NOT the chrome://inspect remote-debugging
    /// switch: that raises an Allow sheet on every connection and blocks.
    /// OFF: the legacy setup — a Nexus-owned automation Chrome on a CDP port plus
    /// a per-session `@playwright/mcp` server.
    static var browserUsesRealChrome: Bool {
        get { UserDefaults.standard.object(forKey: browserUsesRealChromeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: browserUsesRealChromeKey) }
    }

    /// True when sessions should be launched with the legacy browser MCP server
    /// (and Nexus should run its own automation Chrome for it).
    static var browserMCPEnabled: Bool { browserAutomationEnabled && !browserUsesRealChrome }

    /// Whether the automation Chrome window runs invisibly. Off by default —
    /// visibility is a deliberate trust signal, since agents drive your real
    /// logged-in browser identity.
    static var browserAutomationHeadless: Bool {
        get { UserDefaults.standard.bool(forKey: browserAutomationHeadlessKey) }
        set { UserDefaults.standard.set(newValue, forKey: browserAutomationHeadlessKey) }
    }

    static let highCPUThresholdPercentKey = "highCPUThresholdPercent"

    /// A session sustaining CPU% above this for ~60s gets logged as a
    /// `resource.highCPU` metric event — the guardrail against a repeat of
    /// silently runaway resource use. Tunable here if 50% proves too
    /// sensitive or not sensitive enough.
    static var highCPUThresholdPercent: Double {
        get {
            let d = UserDefaults.standard
            guard d.object(forKey: highCPUThresholdPercentKey) != nil else { return 50.0 }
            return d.double(forKey: highCPUThresholdPercentKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: highCPUThresholdPercentKey) }
    }

    static let autoDormantEnabledKey = "autoDormantEnabled"
    static let autoDormantMinutesKey = "autoDormantMinutes"

    /// Auto-sleep idle agent sessions to bound memory (prevents the Mac hitting
    /// memory pressure / jetsam kills). On by default.
    static var autoDormantEnabled: Bool {
        get { UserDefaults.standard.object(forKey: autoDormantEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoDormantEnabledKey) }
    }

    /// Minutes a session must be continuously idle (not working, not awaiting
    /// approval, not selected) before it's put to sleep.
    static var autoDormantMinutes: Int {
        get {
            let d = UserDefaults.standard
            guard d.object(forKey: autoDormantMinutesKey) != nil else { return 25 }
            return max(5, d.integer(forKey: autoDormantMinutesKey))
        }
        set { UserDefaults.standard.set(max(5, newValue), forKey: autoDormantMinutesKey) }
    }

    static let collapsedProjectsKey = "collapsedProjectIDs"

    /// Sidebar project sections the user has collapsed (by `Project.id.uuidString`).
    /// Expanded is the default — a project only appears here once collapsed.
    static var collapsedProjectIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: collapsedProjectsKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: collapsedProjectsKey) }
    }
}
