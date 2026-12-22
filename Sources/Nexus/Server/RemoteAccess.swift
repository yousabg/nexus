import Darwin
import Foundation
import Network
import Security

/// Rules for the iPhone companion's connection.
///
/// The server controls agents that can run commands, so it is off until the user
/// turns it on, and even then it is never offered to the local network. It
/// listens on this Mac (loopback) and, if Tailscale is running, on the Mac's
/// Tailscale address, where WireGuard encrypts the traffic.
enum RemoteAccess {
    static let enabledKey = "phoneAccessEnabled"
    static let port: UInt16 = 8765
    private static let tokenKey = "nexusRemoteToken"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    // MARK: Pairing token

    static func token() -> String {
        if let existing = UserDefaults.standard.string(forKey: tokenKey), !existing.isEmpty { return existing }
        return regenerateToken()
    }

    @discardableResult
    static func regenerateToken() -> String {
        let token = makeToken()
        UserDefaults.standard.set(token, forKey: tokenKey)
        return token
    }

    /// 256 random bits, URL-safe.
    static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "no secure randomness available")
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Compares without stopping at the first difference.
    static func matches(_ candidate: String, _ token: String) -> Bool {
        let a = Array(candidate.utf8), b = Array(token.utf8)
        guard !b.isEmpty, a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    // MARK: Who may connect

    /// Loopback, or an address inside Tailscale's own ranges.
    static func isAllowed(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let address): return isAllowedIPv4([UInt8](address.rawValue))
        case .ipv6(let address):
            if address.isLoopback { return true }
            if let v4 = address.asIPv4 { return isAllowedIPv4([UInt8](v4.rawValue)) }
            return false
        default: return false
        }
    }

    private static func isAllowedIPv4(_ b: [UInt8]) -> Bool {
        b.count == 4 && (b[0] == 127 || isTailscale(b))
    }

    /// 100.64.0.0/10
    private static func isTailscale(_ b: [UInt8]) -> Bool { b[0] == 100 && (b[1] & 0xC0) == 64 }

    static func isTailscaleAddress(_ text: String) -> Bool {
        guard let address = IPv4Address(text) else { return false }
        return isTailscale([UInt8](address.rawValue))
    }

    /// A page open in the user's browser can reach loopback too; browsers always
    /// send an http(s) Origin, the iPhone app does not.
    static func isBrowserOrigin(_ origin: String) -> Bool {
        let value = origin.lowercased()
        return value == "null" || value.hasPrefix("http://") || value.hasPrefix("https://")
    }

    /// This Mac's Tailscale address, if it has one. Tunnel interfaces only, so a
    /// carrier or router handing out 100.64.x.x is not mistaken for Tailscale.
    static func tailscaleAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var cursor = list
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            guard String(cString: entry.ifa_name).hasPrefix("utun"),
                  let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if isTailscaleAddress(text) { return text }
        }
        return nil
    }

    /// Only plain image extensions; anything else could smuggle in a path.
    static func safeImageExtension(_ ext: String) -> String {
        let clean = ext.lowercased()
        return imageExtensions.contains(clean) ? clean : "png"
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp"]
}

/// Slows down token guessing: five wrong tokens from one address in a minute and
/// that address is refused until the minute is up.
struct AuthThrottle {
    static let limit = 5
    static let window: TimeInterval = 60
    private var failures: [String: [Date]] = [:]

    mutating func recordFailure(from host: String, at now: Date = Date()) {
        failures = failures.mapValues { $0.filter { now.timeIntervalSince($0) < Self.window } }.filter { !$0.value.isEmpty }
        failures[host, default: []].append(now)
    }

    func isBlocked(_ host: String, at now: Date = Date()) -> Bool {
        (failures[host] ?? []).filter { now.timeIntervalSince($0) < Self.window }.count >= Self.limit
    }
}
