import Foundation

// nexus-mcp: a thin relay the CLIs spawn as their stdio MCP server.
//
// It connects to the Nexus app's unix domain socket, sends a one-line
// handshake with its session id, then pumps bytes both directions:
//   CLI stdin  → socket   (JSON-RPC requests)
//   socket     → CLI stdout (JSON-RPC responses)
// All protocol/routing logic lives in the app; this stays dumb on purpose.

func arg(_ name: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
    return a[i + 1]
}

let sessionID = arg("--session") ?? "unknown"
let socketPath = arg("--socket")
    ?? (NSHomeDirectory() + "/Library/Application Support/Nexus/mcp.sock")

// Connect to the app's unix socket.
let fd = socket(AF_UNIX, SOCK_STREAM, 0)
guard fd >= 0 else { exit(1) }

var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
_ = socketPath.withCString { src in
    withUnsafeMutablePointer(to: &addr.sun_path) {
        $0.withMemoryRebound(to: CChar.self, capacity: 104) { dst in
            strncpy(dst, src, 103)
        }
    }
}
let len = socklen_t(MemoryLayout<sockaddr_un>.size)
let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) }
}
guard connected == 0 else { exit(1) }

// Handshake: identify which session this connection belongs to.
_ = ("\(sessionID)\n").withCString { write(fd, $0, strlen($0)) }

// socket → stdout on a background thread.
// socket → stdout (JSON-RPC responses) on a background thread.
let reader = Thread {
    var buf = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = read(fd, &buf, buf.count)
        if n <= 0 { exit(0) }
        var off = 0
        while off < n {
            let w = buf.withUnsafeBytes { write(1, $0.baseAddress!.advanced(by: off), n - off) }
            if w <= 0 { exit(0) }
            off += w
        }
    }
}
reader.start()

// stdin → socket (JSON-RPC requests) on the main thread.
var buf = [UInt8](repeating: 0, count: 4096)
while true {
    let n = read(0, &buf, buf.count)
    if n <= 0 { break }
    var off = 0
    while off < n {
        let w = buf.withUnsafeBytes { write(fd, $0.baseAddress!.advanced(by: off), n - off) }
        if w <= 0 { break }
        off += w
    }
}
close(fd)
