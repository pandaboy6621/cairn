import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Keeps two Cairn processes on this computer from writing the backup folder at once
/// (an automatic backup firing while the user presses Sync Now). An flock on a file in
/// this computer's own state folder, never on the NAS, where locks can't be trusted.
/// Waits for the other one to finish; held only while files are being written.
public enum CairnLock {
    /// `~/Library/Application Support/Cairn/cairn.lock` on a Mac, `~/.local/state/cairn/cairn.lock` on Linux.
    public static var defaultURL: URL {
        #if os(macOS)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Cairn", isDirectory: true)
        #else
        let state = ProcessInfo.processInfo.environment["XDG_STATE_HOME"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/state")
        let base = state.appendingPathComponent("cairn", isDirectory: true)
        #endif
        return base.appendingPathComponent("cairn.lock")
    }

    public struct Busy: Error, LocalizedError {
        public var errorDescription: String? { "Another Cairn backup or sync is still running. Try again in a minute." }
    }

    /// Runs `body` holding the lock, waiting up to `timeout` seconds for it.
    public static func with<T>(_ url: URL = defaultURL, timeout: TimeInterval = 300, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { return try body() } // can't make the lock file: don't block the work over it
        defer { close(fd) } // closing releases the lock
        let deadline = Date().addingTimeInterval(timeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, Date() < deadline else { throw Busy() }
            usleep(200_000)
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
