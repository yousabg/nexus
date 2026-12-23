import Foundation

/// Thread-safe capture of a session's raw output. SwiftTerm may deliver process
/// bytes on a background queue, so this stays off the main actor and preserves
/// ordering by appending synchronously on the delivering thread.
final class OutputTap: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = [UInt8]()
    private let cap = 128 * 1024

    func append(_ slice: ArraySlice<UInt8>) {
        lock.lock()
        buffer.append(contentsOf: slice)
        if buffer.count > cap { buffer.removeFirst(buffer.count - cap) }
        lock.unlock()
    }

    /// The most recent output, up to the cap.
    var recent: Data {
        lock.lock(); defer { lock.unlock() }
        return Data(buffer)
    }
}
