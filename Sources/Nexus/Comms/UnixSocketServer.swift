import Foundation

/// One accepted connection: newline-delimited reads, thread-safe writes.
final class SocketConnection {
    private let fd: Int32
    private let writeLock = NSLock()
    private let lineLock = NSLock()
    private var sessionID: String?
    private var onLineHandler: ((String) -> Void)?
    private var pending: [String] = []

    var onClose: (() -> Void)?

    init(fd: Int32) { self.fd = fd }

    func send(_ line: String) {
        let bytes = Array((line + "\n").utf8)
        writeLock.lock(); defer { writeLock.unlock() }
        bytes.withUnsafeBufferPointer { buf in
            var off = 0
            while off < buf.count {
                let w = write(fd, buf.baseAddress! + off, buf.count - off)
                if w <= 0 { break }
                off += w
            }
        }
    }

    /// Attaches the line handler, flushing any lines that arrived before the
    /// session was registered (avoids dropping the `initialize` request).
    func setOnLine(_ handler: @escaping (String) -> Void) {
        lineLock.lock()
        onLineHandler = handler
        let buffered = pending
        pending = []
        lineLock.unlock()
        for line in buffered { handler(line) }
    }

    private func deliver(_ line: String) {
        lineLock.lock()
        let handler = onLineHandler
        if handler == nil { pending.append(line) }
        lineLock.unlock()
        handler?(line)
    }

    /// Reads on a background thread; the first line is the handshake (session id).
    /// Captures `self` strongly so the connection lives for the socket's lifetime.
    func start(onHandshake: @escaping (String) -> Void) {
        Thread.detachNewThread {
            var buffer = Data()
            var raw = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(self.fd, &raw, raw.count)
                if n <= 0 { break }
                buffer.append(contentsOf: raw[0..<n])
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex...nl)
                    if self.sessionID == nil {
                        self.sessionID = line
                        onHandshake(line)
                    } else {
                        self.deliver(line)
                    }
                }
            }
            close(self.fd)
            self.onClose?()
        }
    }
}

/// A minimal unix-domain-socket server. Accepts relay connections from the
/// per-session MCP helpers and hands each one to `onConnect`.
final class UnixSocketServer {
    private let path: String
    private var listenFD: Int32 = -1

    /// (connection, sessionId) — invoked on a background thread at handshake.
    var onConnect: ((SocketConnection, String) -> Void)?

    init(path: String) { self.path = path }

    func start() {
        unlink(path)
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        _ = path.withCString { src in
            withUnsafeMutablePointer(to: &addr.sun_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: 104) { strncpy($0, src, 103) }
            }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listenFD, $0, len) }
        }
        chmod(path, 0o600)   // this user only
        guard bound == 0, listen(listenFD, 16) == 0 else { close(listenFD); return }

        Thread.detachNewThread { [weak self] in
            guard let self else { return }
            while true {
                let clientFD = accept(self.listenFD, nil, nil)
                if clientFD < 0 { break }
                let conn = SocketConnection(fd: clientFD)
                conn.start { sessionID in self.onConnect?(conn, sessionID) }
            }
        }
    }
}
