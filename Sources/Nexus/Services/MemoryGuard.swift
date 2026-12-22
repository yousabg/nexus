import Darwin
import Foundation

/// Watches for the Mac running out of memory, which a few agents plus an
/// emulator or a runaway script can cause. When memory gets low it tells the
/// heaviest agents; if the user opted in, it stops the largest process an agent
/// started before macOS locks up.
enum MemoryGuard {
    static let warnKey = "memoryGuardWarns"
    static let stopKey = "memoryGuardStops"

    static var warns: Bool { UserDefaults.standard.object(forKey: warnKey) as? Bool ?? true }
    static var stops: Bool { UserDefaults.standard.bool(forKey: stopKey) }

    static let checkInterval: TimeInterval = 20
    static let warnCooldown: TimeInterval = 20 * 60
    static let stopCooldown: TimeInterval = 45
    /// An agent has to be using at least this much to be worth interrupting.
    static let heavyAgentMB = 1000.0
    /// Stopping anything smaller would not help.
    static let stoppableMB = 300.0

    enum Severity: Int { case ok, warning, critical }

    struct Reading {
        /// 1 normal, 2 warning, 4 critical.
        var pressureLevel: Int
        var freePercent: Int
        var swapGB: Double
        var ramGB: Double
    }

    /// macOS flips to pressure level 2 for seconds at a time with half the memory
    /// free, so on its own that is not a warning. Swap limits scale with the RAM.
    static func severity(_ r: Reading) -> Severity {
        if r.pressureLevel >= 4 || r.freePercent <= 7 || r.swapGB >= r.ramGB * 0.7 { return .critical }
        if r.freePercent <= 15 || r.swapGB >= r.ramGB * 0.45 { return .warning }
        if r.pressureLevel >= 2, r.freePercent <= 30 || r.swapGB >= r.ramGB * 0.3 { return .warning }
        return .ok
    }

    static func read() -> Reading? {
        guard let level = sysctlInt("kern.memorystatus_vm_pressure_level"),
              let free = sysctlInt("kern.memorystatus_level") else { return nil }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 else { return nil }
        let gb = 1_073_741_824.0
        return Reading(pressureLevel: level, freePercent: free, swapGB: Double(swap.xsu_used) / gb,
                       ramGB: Double(ProcessInfo.processInfo.physicalMemory) / gb)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
    }

    /// Never stopped: the agents themselves, their shells, and Nexus's helpers.
    private static let protectedNames: Set<String> = [
        "claude", "codex", "nexus-mcp", "Nexus", "zsh", "bash", "sh", "login", "tmux",
    ]

    static func isProtected(command: String) -> Bool {
        if command.contains("codex-session.py") || command.contains("Google Chrome.app") { return true }
        // Paths may contain spaces, so test the name before the first argument
        // both ways round.
        let first = command.split(separator: " ").first.map(String.init) ?? command
        let name = (first as NSString).lastPathComponent
        return protectedNames.contains(name.hasPrefix("-") ? String(name.dropFirst()) : name)
            || command.contains("Nexus.app/Contents/MacOS/")
    }

    /// The largest process worth stopping, given (id, command, megabytes).
    static func victim<ID>(among processes: [(id: ID, command: String, memoryMB: Double)]) -> ID? {
        processes.filter { $0.memoryMB >= stoppableMB && !isProtected(command: $0.command) }
            .max { $0.memoryMB < $1.memoryMB }?.id
    }
}
