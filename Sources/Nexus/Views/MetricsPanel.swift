import SwiftUI
import Charts

/// Loads + aggregates everything the Metrics dashboard shows. Light live tiles
/// react to `@Published` sources directly; the heavier readers (tokens, tool
/// stats, workspace sizes) load off the main actor on open + a timer + manual
/// refresh, each cached so polling is cheap.
@MainActor
final class MetricsModel: ObservableObject {
    enum Window: String, CaseIterable, Hashable {
        case today, week, month, all
        var label: String {
            switch self {
            case .today: return "TODAY"; case .week: return "7D"
            case .month: return "30D"; case .all: return "ALL"
            }
        }
        var since: Date? {
            let cal = Calendar.current
            switch self {
            case .today: return cal.startOfDay(for: Date())
            case .week: return Date().addingTimeInterval(-7 * 86_400)
            case .month: return Date().addingTimeInterval(-30 * 86_400)
            case .all: return nil
            }
        }
    }

    @Published var window: Window = .week { didSet { refresh() } }
    @Published private(set) var events: [MetricEvent] = []
    @Published private(set) var rollups: [MetricDailyRollup] = []

    // Heavy, cached readers.
    @Published private(set) var tokenRows: [(target: UsageTarget, usage: SessionUsage)] = []
    @Published private(set) var totalUsage = SessionUsage()
    @Published private(set) var toolStats: [ToolStat] = []
    @Published private(set) var workspaceSizes: [WorkspaceSizer.Size] = []

    struct SamplePoint: Identifiable { let id = UUID(); let date: Date; let value: Double }

    /// App CPU% / memory over time, from the 5-min `resource.appTotalSample`
    /// events already in the log (respects the selected window).
    var cpuTimeline: [SamplePoint] {
        events.filter { $0.category == "resource" && $0.type == "appTotalSample" }
            .compactMap { e in e.cpuPercent.map { SamplePoint(date: e.at, value: $0) } }
    }
    var memoryTimeline: [SamplePoint] {
        events.filter { $0.category == "resource" && $0.type == "appTotalSample" }
            .compactMap { e in e.memoryMB.map { SamplePoint(date: e.at, value: $0) } }
    }

    /// Cost-weighted tokens actually consumed per ~10-min interval, from diffing
    /// the `usage.totalSample` series (a dormant session's transcript doesn't
    /// grow, so the delta is real consumption). A session deletion drops the
    /// running total, so negative deltas are clamped to 0.
    var tokenRate: [SamplePoint] {
        let samples = events.filter { $0.category == "usage" && $0.type == "totalSample" }
            .compactMap { e -> (Date, Int)? in e.weightedTokens.map { (e.at, $0) } }
            .sorted { $0.0 < $1.0 }
        guard samples.count >= 2 else { return [] }
        return (1..<samples.count).map { i in
            SamplePoint(date: samples[i].0, value: Double(max(0, samples[i].1 - samples[i - 1].1)))
        }
    }

    /// Reloads the event log + heavy readers for the current window.
    func refresh(targets: [UsageTarget] = [], projects: [(id: UUID, name: String, path: String)] = []) {
        let since = window.since
        let includeRollups = window == .all
        Task.detached(priority: .utility) {
            let loadedEvents = MetricsStore.events(since: since)
            let loadedRollups = includeRollups ? MetricsStore.dailyRollups() : []
            await MainActor.run { self.events = loadedEvents; self.rollups = loadedRollups }
        }
        refreshHeavy(targets: targets)
        if !projects.isEmpty {
            WorkspaceSizer.scan(projects) { [weak self] sizes in self?.workspaceSizes = sizes }
        } else {
            workspaceSizes = WorkspaceSizer.cached()
        }
    }

    /// Tokens + tool stats (transcript-derived) off the main actor.
    func refreshHeavy(targets: [UsageTarget]) {
        guard !targets.isEmpty else { return }
        Task.detached(priority: .utility) {
            let rows = targets.map { (target: $0, usage: UsageReader.usage(for: $0)) }
                .filter { !$0.usage.isEmpty }
                .sorted { $0.usage.weightedTokens > $1.usage.weightedTokens }
            let total = rows.reduce(SessionUsage()) { $0 + $1.usage }
            let tools = ToolStatsReader.aggregate(targets)
            await MainActor.run {
                self.tokenRows = rows
                self.totalUsage = total
                self.toolStats = tools
            }
        }
    }

    // Operational-card aggregation (unchanged).
    func count(_ category: String, _ type: String) -> Int {
        let raw = events.lazy.filter { $0.category == category && $0.type == type }.count
        let rolled = rollups.filter { $0.category == category && $0.type == type }.reduce(0) { $0 + $1.count }
        return raw + rolled
    }
    func durationStats(_ category: String, _ type: String) -> (avgMS: Int, maxMS: Int, n: Int) {
        let raw = events.lazy.filter { $0.category == category && $0.type == type }.compactMap(\.durationMS)
        let matching = rollups.filter { $0.category == category && $0.type == type }
        let sum = raw.reduce(0, +) + matching.reduce(0) { $0 + $1.durationSumMS }
        let n = raw.count + matching.reduce(0) { $0 + $1.durationSampleCount }
        let maxMS = max(raw.max() ?? 0, matching.map(\.durationMaxMS).max() ?? 0)
        guard n > 0 else { return (0, 0, 0) }
        return (sum / n, maxMS, n)
    }
    func peakCPUPercent(_ category: String, _ type: String) -> Double? {
        events.lazy.filter { $0.category == category && $0.type == type }.compactMap(\.cpuPercent).max()
    }
}

/// Graph-driven operational dashboard (a window): live agent/token/CPU tiles,
/// charts for what's using the most tokens/CPU, which tools are called and how
/// long they take, workspace storage, plus the operational-reliability cards.
struct MetricsPanel: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var resourceMonitor: ResourceMonitor
    @StateObject private var model = MetricsModel()
    @State private var timer: Timer?

    private var agentSessions: [TerminalSession] { appState.sessions.filter { $0.agent.isAgent } }
    private var runningAgents: Int { agentSessions.filter(\.isRunning).count }
    private var workingAgents: Int { agentSessions.filter(\.isWorking).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.stroke).frame(height: 1)
            windowPicker
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    kpiRow
                    resourceCharts
                    tokenRateChart
                    tokenChart
                    tokenBreakdown
                    cpuChart
                    toolCharts
                    storageChart
                    Divider().overlay(Theme.stroke)
                    operationalCards
                }
                .padding(14)
            }
        }
        .background(Theme.panel)
        .onAppear { load(); startTimer() }
        .onDisappear { timer?.invalidate() }
    }

    // MARK: Chrome

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.bar.fill").font(.system(size: 11)).foregroundStyle(Theme.accent)
            Text("METRICS").font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(2)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Button { load() } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            }.buttonStyle(.plain).help("Refresh")
        }
        .padding(.horizontal, 14).padding(.top, 26).padding(.bottom, 9)
    }

    private var windowPicker: some View {
        ThemedSegmented(selection: $model.window, options: MetricsModel.Window.allCases.map {
            (value: $0, label: $0.label, systemImage: "clock", tint: Theme.accent)
        })
        .padding(.horizontal, 14).padding(.bottom, 10)
    }

    private func load() {
        let targets = agentSessions.map(UsageTarget.init)
        let projects = appState.projects.map { (id: $0.id, name: $0.name, path: $0.directoryURL.path) }
        model.refresh(targets: targets, projects: projects)
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in model.refreshHeavy(targets: agentSessions.map(UsageTarget.init)) }
        }
    }

    // MARK: KPI tiles (live)

    private var kpiRow: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            kpiTile("AGENTS", "\(runningAgents)/\(agentSessions.count)", "running", Theme.running)
            kpiTile("WORKING", "\(workingAgents)", "generating now", Theme.working)
            kpiTile("TOKENS", model.totalUsage.weightedTokens.compactTokens, "cost-weighted", Theme.accent)
            kpiTile("CPU NOW", String(format: "%.0f%%", resourceMonitor.current.appTotalCPU), "whole app tree",
                    resourceMonitor.current.appTotalCPU >= Preferences.highCPUThresholdPercent ? Theme.warn : Theme.accent)
            kpiTile("MEMORY", String(format: "%.0f MB", resourceMonitor.current.appTotalMemoryMB), "resident", Theme.accent)
            kpiTile("OUTPUT", model.totalUsage.outputTokens.compactTokens, "the expensive half", Theme.warn)
        }
    }

    private func kpiTile(_ label: String, _ value: String, _ note: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
            Text(value).font(.system(size: 22, weight: .bold, design: .monospaced)).foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(note).font(Theme.monoTiny).foregroundStyle(Theme.textDim).lineLimit(1)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .themedPanel(Theme.background)
    }

    // MARK: Charts

    private var resourceCharts: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.cpuTimeline.count >= 2 {
                timeSeriesCard("APP CPU OVER TIME", unit: "%", points: model.cpuTimeline, tint: Theme.accent)
            }
            if model.memoryTimeline.count >= 2 {
                timeSeriesCard("APP MEMORY OVER TIME", unit: "MB", points: model.memoryTimeline, tint: Theme.codex)
            }
            if model.cpuTimeline.count < 2 {
                emptyNote("CPU/memory history builds up over time (sampled every 5 min)")
            }
        }
    }

    /// Tokens consumed over time — the before/after view. Watch the band drop
    /// after a usage change lands.
    private var tokenRateChart: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.tokenRate.count >= 2 {
                timeSeriesCard("TOKENS USED OVER TIME", unit: "tok", points: model.tokenRate, tint: Theme.accent)
                Text("cost-weighted tokens consumed per ~10-min sample — lower is cheaper")
                    .font(Theme.monoTiny).foregroundStyle(Theme.textDim)
            } else {
                Text("TOKENS USED OVER TIME").font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
                emptyNote("builds up over time (sampled every ~10 min while Nexus runs)")
            }
        }
    }

    private var tokenChart: some View {
        let rows = model.tokenRows.prefix(8).map { row in
            BarRow(label: row.target.title, value: Double(row.usage.weightedTokens),
                   valueLabel: row.usage.weightedTokens.compactTokens, color: Theme.accent(for: row.target.agent))
        }
        return chartCard("TOP SESSIONS BY TOKENS", note: "what's using the most usage (cost-weighted)", rows: Array(rows))
    }

    /// The token detail that used to live in the standalone Usage window:
    /// output vs fresh-input vs cache reads, and the cache-hit rate (higher =
    /// cheaper). Folded into Metrics so it's all in one place.
    private var tokenBreakdown: some View {
        let u = model.totalUsage
        let cacheable = u.freshInputTokens + u.cacheReadTokens
        let hit: Double = cacheable > 0 ? Double(u.cacheReadTokens) / Double(cacheable) : 0
        let rawLabel = u.totalTokens.compactTokens
        let note = "\(rawLabel) raw · cache reads cost ~10%, output ~5×, so tokens above are cost-weighted"
        return card("TOKEN BREAKDOWN", note: note) {
            row("output", u.outputTokens.compactTokens)
            row("fresh input", u.freshInputTokens.compactTokens)
            row("from cache", u.cacheReadTokens.compactTokens)
            if cacheable > 0 {
                HStack {
                    Text("cache hit").font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text(String(format: "%.0f%%", hit * 100))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(hit > 0.7 ? Theme.running : Theme.warn)
                }
            }
        }
    }

    private var cpuChart: some View {
        let rows = resourceMonitor.current.perSession.compactMap { id, usage -> BarRow? in
            guard usage.cpu > 0.5, let s = appState.session(id) else { return nil }
            return BarRow(label: s.title, value: usage.cpu, valueLabel: String(format: "%.0f%%", usage.cpu),
                          color: Theme.accent(for: s.agent))
        }.sorted { $0.value > $1.value }
        return chartCard("TOP SESSIONS BY CPU NOW", note: "what's burning CPU right now", rows: Array(rows.prefix(8)),
                         emptyText: "nothing above 0.5% CPU right now")
    }

    private var toolCharts: some View {
        let byCount = model.toolStats.sorted { $0.count > $1.count }.prefix(8).map { t in
            BarRow(label: t.displayName, value: Double(t.count), valueLabel: "\(t.count)",
                   color: t.isMCP ? Theme.accent : Theme.terminalTint)
        }
        let byDuration = model.toolStats.filter { $0.avgDurationMS > 0 }.sorted { $0.avgDurationMS > $1.avgDurationMS }
            .prefix(8).map { t in
                BarRow(label: t.displayName, value: Double(t.avgDurationMS), valueLabel: formatMS(t.avgDurationMS),
                       color: t.isMCP ? Theme.accent : Theme.terminalTint)
            }
        return VStack(alignment: .leading, spacing: 14) {
            chartCard("TOOL CALLS", note: "which tools agents call (MCP teal · built-in slate)", rows: Array(byCount),
                      emptyText: "no tool calls recorded yet")
            chartCard("SLOWEST TOOLS (avg)", note: "how long each tool takes on average", rows: Array(byDuration))
        }
    }

    private var storageChart: some View {
        let rows = model.workspaceSizes.prefix(10).map { s in
            BarRow(label: s.name, value: Double(s.bytes), valueLabel: formatBytes(s.bytes), color: Theme.accent)
        }
        return chartCard("WORKSPACE STORAGE", note: "on-disk size per project (build artifacts included)",
                         rows: Array(rows), emptyText: "scanning")
    }

    // MARK: Chart building blocks

    private func chartCard(_ title: String, note: String, rows: [BarRow], emptyText: String = "no data") -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
            if rows.isEmpty {
                emptyNote(emptyText)
            } else {
                Chart(rows) { row in
                    BarMark(
                        x: .value("value", row.value),
                        y: .value("label", row.label)
                    )
                    .foregroundStyle(row.color.opacity(0.85))
                    .cornerRadius(3)
                    .annotation(position: .trailing, alignment: .leading) {
                        Text(row.valueLabel).font(Theme.monoTiny).foregroundStyle(Theme.textDim)
                    }
                }
                // Largest at top: order the categorical axis by descending value.
                .chartYScale(domain: rows.sorted { $0.value < $1.value }.map(\.label))
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(preset: .aligned, position: .leading) { _ in
                        AxisValueLabel().font(Theme.monoTiny).foregroundStyle(Theme.textSecondary)
                    }
                }
                .frame(height: CGFloat(rows.count) * 26 + 8)
                .padding(10)
                .themedPanel(Theme.background)
            }
            Text(note).font(Theme.monoTiny).foregroundStyle(Theme.textDim)
        }
    }

    private func timeSeriesCard(_ title: String, unit: String, points: [MetricsModel.SamplePoint], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
            Chart(points) { p in
                AreaMark(x: .value("t", p.date), y: .value(unit, p.value))
                    .foregroundStyle(.linearGradient(colors: [tint.opacity(0.35), tint.opacity(0.03)],
                                                     startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("t", p.date), y: .value(unit, p.value))
                    .foregroundStyle(tint).lineStyle(StrokeStyle(lineWidth: 2))
            }
            .chartXAxis {
                AxisMarks { _ in
                    AxisGridLine().foregroundStyle(Theme.stroke.opacity(0.5))
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day()).font(Theme.monoTiny)
                        .foregroundStyle(Theme.textDim)
                }
            }
            .chartYAxis {
                AxisMarks { _ in
                    AxisGridLine().foregroundStyle(Theme.stroke.opacity(0.5))
                    AxisValueLabel().font(Theme.monoTiny).foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(height: 140)
            .padding(10)
            .themedPanel(Theme.background)
        }
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text).font(Theme.monoTiny).foregroundStyle(Theme.textDim)
            .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 14)
            .themedPanel(Theme.background)
    }

    // MARK: Operational cards (kept, below the charts)

    private var operationalCards: some View {
        VStack(alignment: .leading, spacing: 14) {
            reliabilityCard
            responsivenessCard
            usageLimitCard
            commsCard
            scheduleCard
            remoteCard
        }
    }

    private var reliabilityCard: some View {
        card("RELIABILITY · SESSIONS", note: "where sessions actually break") {
            row("started", model.count("session", "started"))
            row("exited", model.count("session", "exited"))
            row("resume miss", model.count("session", "resumeMiss"), warn: model.count("session", "resumeMiss") > 0)
            row("killed by self-update", model.count("session", "selfUpdateRestart"), warn: model.count("session", "selfUpdateRestart") > 0)
        }
    }
    private var responsivenessCard: some View {
        let s = model.durationStats("approval", "resolved")
        return card("RESPONSIVENESS · APPROVALS", note: "how long agents sit blocked on you") {
            row("prompts raised", model.count("approval", "raised"))
            if s.n > 0 { row("avg wait", formatMS(s.avgMS)); row("longest wait", formatMS(s.maxMS), warn: s.maxMS > 30 * 60_000) }
            else { emptyRow("none in this window") }
        }
    }
    private var usageLimitCard: some View {
        let s = model.durationStats("usageLimit", "autoResumed")
        return card("USAGE LIMITS", note: "how often the cap gets hit") {
            let hits = model.count("usageLimit", "hit")
            row("times hit", hits, warn: hits > 0)
            row("auto-resumed", model.count("usageLimit", "autoResumed"))
            if s.n > 0 { row("avg time capped", formatMS(s.avgMS)) }
        }
    }
    private var commsCard: some View {
        card("COMMS BUS", note: "agent-to-agent coordination") {
            row("messages sent", model.count("comms", "sent"))
            row("rate-limited", model.count("comms", "rateLimited"), warn: model.count("comms", "rateLimited") > 0)
            row("auto-paused (loop guard)", model.count("comms", "autoPaused"), warn: model.count("comms", "autoPaused") > 0)
            row("agents spawned", model.count("comms", "agentSpawned"))
        }
    }
    private var scheduleCard: some View {
        card("SCHEDULED TASKS", note: "recurring work reliability") {
            row("fired", model.count("schedule", "fired"))
            row("completed", model.count("schedule", "completed"))
            row("failed", model.count("schedule", "failed"), warn: model.count("schedule", "failed") > 0)
            row("currently active", appState.scheduledTasks.count)
        }
    }
    private var remoteCard: some View {
        card("REMOTE · MAC ↔ IOS", note: "phone activity") {
            row("connections", model.count("remote", "connected"))
            row("auth failures", model.count("remote", "authFailed"), warn: model.count("remote", "authFailed") > 0)
            row("disconnects", model.count("remote", "disconnected"))
        }
    }

    private func card<Content: View>(_ title: String, note: String, @ViewBuilder rows: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
            VStack(alignment: .leading, spacing: 6) { rows() }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).themedPanel(Theme.background)
            Text(note).font(Theme.monoTiny).foregroundStyle(Theme.textDim)
        }
    }
    private func row(_ label: String, _ value: Int, warn: Bool = false) -> some View { row(label, "\(value)", warn: warn) }
    private func row(_ label: String, _ value: String, warn: Bool = false) -> some View {
        HStack {
            Text(label).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value).font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(warn ? Theme.warn : Theme.textPrimary)
        }
    }
    private func emptyRow(_ text: String) -> some View {
        Text(text).font(Theme.monoTiny).foregroundStyle(Theme.textDim)
    }

    // MARK: Formatting

    private func formatMS(_ ms: Int) -> String {
        if ms < 1000 { return "\(ms)ms" }
        let s = ms / 1000
        if s < 60 { return "\(s)s" }
        let m = s / 60
        return m < 60 ? "\(m)m \(s % 60)s" : "\(m / 60)h \(m % 60)m"
    }
    private func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }
}

/// One horizontal-bar row. `label` is the identity (also its stable id).
private struct BarRow: Identifiable {
    let label: String
    let value: Double
    let valueLabel: String
    let color: Color
    var id: String { label }
}
