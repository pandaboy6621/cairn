#if os(macOS)
import Foundation
import Network

/// Whether a host answers on a TCP port. Read-only: opens a connection and closes it.
public enum Reachability {
    public static func answers(host: String, port: UInt16, timeout: TimeInterval = 3) -> Bool {
        guard let p = NWEndpoint.Port(rawValue: port) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        let done = DispatchSemaphore(value: 0)
        let flag = Flag()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: flag.set(true); done.signal()
            case .failed, .cancelled: done.signal()
            case .waiting: done.signal() // no route or refused: don't wait for a retry
            default: break
            }
        }
        connection.start(queue: DispatchQueue.global(qos: .utility))
        _ = done.wait(timeout: .now() + timeout)
        connection.cancel()
        return flag.get()
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    }
}
#endif
