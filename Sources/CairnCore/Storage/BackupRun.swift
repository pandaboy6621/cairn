import Foundation

/// One backup: takes a scan, applies the user's selection, and writes a snapshot
/// if anything changed. Shared by `cairn backup`, the auto-backup agent and the app.
///
/// The backup folder may be a NAS share that isn't mounted. Then the snapshot goes
/// to a local queue and is copied over on a later run, once the share is back.
/// A missing folder is never created (except Cairn's own default), so an
/// unmounted share can't turn into a stray local folder under /Volumes.
public struct BackupRun: Sendable {
    /// Keeps two writers on this computer from saving at the same moment.
    public var lock: URL = CairnLock.defaultURL
    public var folder: URL
    public var queue: URL
    public var isDefaultFolder: Bool
    /// When to remove this computer's oldest snapshots (off unless set in Settings).
    public var retention: SnapshotRetention.Policy
    /// Reconnects the backup folder's NAS share when it's missing (off unless set in Settings).
    public var connect: @Sendable (URL) -> NASAutoMount.Outcome = BackupRun.connectNAS

    public static let connectNAS: @Sendable (URL) -> NASAutoMount.Outcome = { folder in
        #if os(macOS)
        return NASAutoMount.connectIfNeeded(folder)
        #else
        return .nothingToDo
        #endif
    }

    public init(folder: URL, queue: URL = BackupRun.defaultQueueURL, isDefaultFolder: Bool? = nil,
                retention: SnapshotRetention.Policy = .saved) {
        self.folder = folder
        self.retention = retention
        self.queue = queue
        self.isDefaultFolder = isDefaultFolder
            ?? (folder.standardizedFileURL == BackupFolder.defaultURL.standardizedFileURL)
    }

    /// `~/Library/Application Support/Cairn/Queue`: snapshots waiting for the backup folder.
    public static var defaultQueueURL: URL {
        BackupFolder.defaultURL.deletingLastPathComponent().appendingPathComponent("Queue", isDirectory: true)
    }

    public enum Outcome: Equatable, Sendable {
        case saved(Snapshot)
        case unchanged(Snapshot)
        /// The backup folder is offline; saved locally until it's back.
        case queued(Snapshot)
    }

    public struct Result: Equatable, Sendable {
        public var outcome: Outcome
        /// Queued snapshots copied into the backup folder on this run.
        public var flushed: [Snapshot] = []
        /// Old snapshots removed after saving, to stay within the limits.
        public var pruned = SnapshotRetention.Report()
        /// What reconnecting the NAS did, when the folder was missing.
        public var connected: NASAutoMount.Outcome = .nothingToDo
    }

    public var store: SnapshotStore { SnapshotStore(root: folder) }
    public var queueStore: SnapshotStore { SnapshotStore(root: queue) }

    /// Whether the backup folder is reachable now (creating Cairn's default one).
    public func folderIsAvailable() -> Bool {
        if isDefaultFolder { try? BackupFolder.ensureExists(folder) }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// The selection to back up with when nobody is at the checklist: everything the
    /// scan found, minus what the user unchecked last time.
    public func previousExclusions(device: String) -> [String] {
        (queueStore.latest(device: device) ?? store.latest(device: device))?.info.excluded ?? []
    }

    /// The newest snapshot's manifest for this device, queued or saved.
    public func previousManifest(device: String) -> Manifest? {
        if let q = queueStore.latest(device: device) { return try? queueStore.manifest(of: q) }
        if let s = store.latest(device: device) { return try? store.manifest(of: s) }
        return nil
    }

    /// A Mac that's asleep or has its lid closed reports no displays to a background
    /// scan. That isn't a change: keep the last known arrangement and wallpaper so
    /// the snapshot doesn't differ from the last one for no reason.
    public static func keepingLayout(_ scan: Manifest, from previous: Manifest?) -> Manifest {
        guard scan.layout.displays == nil, let previous, let displays = previous.layout.displays else { return scan }
        var m = scan
        m.layout.displays = displays
        if m.layout.wallpaper == nil { m.layout.wallpaper = previous.layout.wallpaper }
        return m
    }

    /// Applies exclusions to a fresh scan. Returns the manifest to save and the
    /// exclusions to record (kept even for items not present now, so they stay
    /// unchecked if they come back).
    /// Sensitive items count only when the folder has a vault, and are selected
    /// when their secret has been saved (`captured`), unless excluded.
    public static func select(_ scan: Manifest, excluding excluded: [String], hasVault: Bool = false,
                              captured: Set<String> = []) -> (manifest: Manifest, excluded: [String]) {
        var checklist = Checklist(manifest: scan)
        checklist.setSensitiveUnlocked(hasVault)
        checklist.checkCaptured(captured)
        for id in excluded { checklist.setChecked(id, false) }
        // Unsaved secrets aren't "unchecked by the user": leave them out of the record.
        let unchecked = checklist.items.filter {
            !$0.isChecked && ($0.category != .sensitive || captured.contains(Checklist.ref(sensitiveID: $0.id)))
        }.map(\.id)
        return (checklist.exportManifest(), Array(Set(excluded).union(unchecked)).sorted())
    }

    /// Saves `manifest` (already selected) as a snapshot, flushing the queue first.
    public func run(_ manifest: Manifest, excluded: [String], trigger: SnapshotInfo.Trigger,
                    at date: Date = Date(), force: Bool = false) throws -> Result {
        // One writer at a time on this computer (an automatic backup and a manual one, or a sync).
        try CairnLock.with(lock) { try runLocked(manifest, excluded: excluded, trigger: trigger, at: date, force: force) }
    }

    func runLocked(_ manifest: Manifest, excluded: [String], trigger: SnapshotInfo.Trigger,
                   at date: Date, force: Bool) throws -> Result {
        let connected = isDefaultFolder ? .nothingToDo : connect(folder)
        guard folderIsAvailable() else {
            switch try queueStore.save(manifest, excluded: excluded, trigger: trigger, at: date, force: force) {
            case .saved(let s): return Result(outcome: .queued(s), connected: connected)
            case .unchanged(let s): return Result(outcome: .unchanged(s), connected: connected)
            }
        }
        #if os(macOS)
        NASAutoMount.remember(folder: folder)
        #endif
        let flushed = try flushQueue()
        let secrets = Self.secrets(for: manifest, from: VaultStore.readSecrets(in: folder, device: manifest.device.name))
        switch try store.save(manifest, excluded: excluded, trigger: trigger, at: date, force: force, secrets: secrets) {
        case .saved(let s):
            // A clean-up problem never fails the backup that was just saved.
            let pruned = (try? SnapshotRetention.prune(store, device: manifest.device.name, policy: retention, apply: true))
                ?? SnapshotRetention.Report()
            return Result(outcome: .saved(s), flushed: flushed, pruned: pruned, connected: connected)
        case .unchanged(let s): return Result(outcome: .unchanged(s), flushed: flushed, connected: connected)
        }
    }

    /// The device's saved secrets for the refs this manifest includes.
    static func secrets(for manifest: Manifest, from all: SecretsFile) -> SecretsFile {
        let refs = Set(manifest.sensitive.map(\.ref))
        return SecretsFile(secrets: all.secrets.filter { refs.contains($0.key) })
    }

    /// Copies queued snapshots into the backup folder, oldest first, skipping any
    /// that match what's already there, then removes them from the queue.
    public func flushQueue() throws -> [Snapshot] {
        var copied: [Snapshot] = []
        for queued in queueStore.list().reversed() {
            let manifest = try queueStore.manifest(of: queued)
            if case .saved(let s) = try store.save(manifest, excluded: queued.info.excluded,
                                                    trigger: queued.info.trigger, at: queued.info.created,
                                                    secrets: queueStore.secrets(of: queued)) {
                copied.append(s)
            }
            try queueStore.remove(queued)
        }
        return copied
    }
}
