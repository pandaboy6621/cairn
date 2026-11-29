import Foundation

/// Removes a computer's oldest snapshots once it has more than a set number, or
/// they take more than a set size, so the backup folder (often a NAS) doesn't
/// keep growing. Off unless one of the limits is set.
///
/// Only ever touches the one computer's own snapshots, never another's, and always
/// keeps the newest `minimumKept`. Shared font copies that no snapshot (of any
/// computer) uses any more are removed too, once they're a day old, so a font
/// another computer is saving right now is never taken.
public enum SnapshotRetention {
    public struct Policy: Equatable, Sendable {
        /// Keep at most this many snapshots per computer (nil or 0: no limit).
        public var keep: Int?
        /// Keep this computer's snapshots under this many bytes (nil or 0: no limit).
        public var maxBytes: Int64?

        public init(keep: Int? = nil, maxBytes: Int64? = nil) {
            self.keep = keep.flatMap { $0 > 0 ? $0 : nil }
            self.maxBytes = maxBytes.flatMap { $0 > 0 ? $0 : nil }
        }

        public var isOff: Bool { keep == nil && maxBytes == nil }
        public static let off = Policy()

        /// The limits set in the app (shared with `cairn` and the automatic backups).
        public static var saved: Policy {
            let d = AppFolder.defaults
            return Policy(keep: d?.integer(forKey: keepKey), maxBytes: (d?.object(forKey: maxMBKey) as? Int).map { Int64($0) * 1_000_000 })
        }
        public static let keepKey = "snapshotsKeep"
        public static let maxMBKey = "snapshotsMaxMB"
    }

    /// The newest snapshots are always kept, whatever the limits say.
    public static let minimumKept = 3
    /// Unused font copies younger than this are left alone.
    static let fontGrace: TimeInterval = 24 * 60 * 60

    public struct Report: Equatable, Sendable {
        public var removed: [Snapshot] = []
        public var removedFonts: [String] = []
        public var freedBytes: Int64 = 0
        public var isEmpty: Bool { removed.isEmpty && removedFonts.isEmpty }
    }

    /// Which snapshots to remove, oldest first. `snapshots` is newest first (as
    /// `SnapshotStore.list` gives them); `size` measures one.
    public static func toRemove(_ snapshots: [Snapshot], policy: Policy, size: (Snapshot) -> Int64) -> [Snapshot] {
        guard !policy.isOff else { return [] }
        var keepCount = snapshots.count
        if let keep = policy.keep { keepCount = min(keepCount, keep) }
        if let max = policy.maxBytes {
            var total: Int64 = 0
            for (i, s) in snapshots.enumerated() {
                total += size(s)
                if total > max { keepCount = min(keepCount, i); break }
            }
        }
        keepCount = Swift.max(keepCount, minimumKept)
        guard snapshots.count > keepCount else { return [] }
        return Array(snapshots[keepCount...].reversed())
    }

    /// Plans (and with `apply`, does) the clean-up of `device`'s snapshots in `store`.
    @discardableResult
    public static func prune(_ store: SnapshotStore, device: String, policy: Policy, apply: Bool,
                             now: Date = Date()) throws -> Report {
        var report = Report()
        let doomed = toRemove(store.list(device: device), policy: policy, size: size(of:))
        for s in doomed {
            let bytes = size(of: s)
            if apply { try store.remove(s) }
            report.removed.append(s)
            report.freedBytes += bytes
        }
        // Fonts: only once the snapshots are really gone (a dry run counts them as gone).
        let gone = Set(doomed.map(\.url.standardizedFileURL))
        for font in unusedFonts(in: store, ignoring: gone, now: now) {
            let bytes = fileSize(font)
            if apply { try FileManager.default.removeItem(at: font) }
            report.removedFonts.append(font.lastPathComponent)
            report.freedBytes += bytes
        }
        return report
    }

    /// Font copies in the backup folder that no remaining snapshot names. Returns
    /// nothing if any snapshot's manifest can't be read (better to keep a font
    /// than to remove one a snapshot needs).
    static func unusedFonts(in store: SnapshotStore, ignoring gone: Set<URL>, now: Date) -> [URL] {
        let dir = FontStore.folder(in: store.root)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: [.skipsHiddenFiles]), !files.isEmpty else { return [] }
        var used = Set<String>()
        for s in store.list() where !gone.contains(s.url.standardizedFileURL) {
            guard let m = try? store.manifest(of: s) else { return [] }
            for f in m.fonts { used.insert(f.storedName) }
        }
        return files.filter { url in
            guard !used.contains(url.lastPathComponent) else { return false }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            return now.timeIntervalSince(modified) >= fontGrace
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// A snapshot's size on disk: every file in its folder.
    public static func size(of snapshot: Snapshot) -> Int64 {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: snapshot.url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker { total += fileSize(url) }
        return total
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
}
