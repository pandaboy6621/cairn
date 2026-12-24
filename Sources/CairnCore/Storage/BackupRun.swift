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

    /// Copies of each computer's last snapshot (manifest and record, no secrets or fonts),
    /// kept on this computer. With the backup folder offline, they still say what was
    /// unchecked and what the last backup held.
    var lastStore: SnapshotStore { SnapshotStore(root: queue.appendingPathComponent("last", isDirectory: true)) }

    /// The newest snapshot known here: queued, in the backup folder, or the local copy.
    func newest(device: String) -> (snapshot: Snapshot, store: SnapshotStore)? {
        for s in [queueStore, store, lastStore] {
            if let found = s.latest(device: device) { return (found, s) }
        }
        return nil
    }

    func rememberLast(_ snapshot: Snapshot) {
        let fm = FileManager.default
        let device = snapshot.info.device
        guard lastStore.latest(device: device)?.info != snapshot.info else { return }
        let dir = lastStore.deviceURL(device).appendingPathComponent("latest", isDirectory: true)
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // The record goes last: without it the copy doesn't count as a snapshot.
        for name in [SnapshotStore.manifestName, SnapshotStore.infoName] {
            guard let data = try? Data(contentsOf: snapshot.url.appendingPathComponent(name)),
                  (try? data.write(to: dir.appendingPathComponent(name), options: .atomic)) != nil else { return }
        }
    }

    /// Connects the backup folder's share now, so what's read next (saved secrets, the
    /// last snapshot, mounted shares) is really there. `run` won't try again.
    public mutating func connectFirst() {
        guard !isDefaultFolder else { return }
        let outcome = connect(folder)
        connect = { _ in outcome }
    }

    /// The selection to back up with when nobody is at the checklist: everything the
    /// scan found, minus what the user unchecked last time.
    public func previousExclusions(device: String) -> [String] {
        newest(device: device)?.snapshot.info.excluded ?? []
    }

    /// The newest snapshot's manifest for this device: queued, saved, or remembered here.
    public func previousManifest(device: String) -> Manifest? {
        newest(device: device).flatMap { try? $0.store.manifest(of: $0.snapshot) }
    }

    /// Fills in what a background scan couldn't see, from the last snapshot, so the new
    /// one doesn't differ for no reason:
    /// - Asleep or with the lid closed there are no displays, and an undocked laptop has
    ///   only its own: keep the arrangement with the external monitors.
    /// - Just after waking, macOS can list no Wi-Fi networks at all.
    /// - With the backup folder unreachable (`offline`), network shares aren't mounted.
    public static func keepingUnseen(_ scan: Manifest, from previous: Manifest?, offline: Bool = false) -> Manifest {
        guard let previous else { return scan }
        var m = scan
        if let old = previous.layout.displays {
            let undocked = m.layout.displays.map { now in
                !now.displays.contains { !$0.builtin } && old.displays.contains { !$0.builtin }
            } ?? true
            if undocked {
                m.layout.displays = old
                if let pictures = previous.layout.wallpaper?.pictures {
                    let now = Dictionary((m.layout.wallpaper?.pictures ?? []).map { ($0.display, $0) }, uniquingKeysWith: { a, _ in a })
                    m.layout.wallpaper = WallpaperLayout(pictures: pictures.map { now[$0.display] ?? $0 },
                                                         include: m.layout.wallpaper?.include ?? true)
                }
            }
        }
        if !m.sensitive.contains(where: { $0.type == wifi }) {
            m.sensitive += previous.sensitive.filter { $0.type == wifi }
        }
        if offline {
            let seen = Set(m.shares.map(\.url))
            m.shares += previous.shares.filter { !seen.contains($0.url) }
        }
        return m == scan ? scan : m.normalized()
    }
    private static let wifi = "wifi"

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
            var manifest = manifest
            // The vault is in the folder, so nothing sensitive could be selected: keep the last selection.
            if manifest.sensitive.isEmpty { manifest.sensitive = previousManifest(device: manifest.device.name)?.sensitive ?? [] }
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
            rememberLast(s)
            // A clean-up problem never fails the backup that was just saved.
            let pruned = (try? SnapshotRetention.prune(store, device: manifest.device.name, policy: retention, apply: true))
                ?? SnapshotRetention.Report()
            return Result(outcome: .saved(s), flushed: flushed, pruned: pruned, connected: connected)
        case .unchanged(let s):
            rememberLast(s)
            return Result(outcome: .unchanged(s), flushed: flushed, connected: connected)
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
            // Queued without its secrets (they live in the folder): add them now.
            var secrets = queueStore.secrets(of: queued)
            if secrets.secrets.isEmpty {
                secrets = Self.secrets(for: manifest, from: VaultStore.readSecrets(in: folder, device: manifest.device.name))
            }
            if case .saved(let s) = try store.save(manifest, excluded: queued.info.excluded,
                                                    trigger: queued.info.trigger, at: queued.info.created,
                                                    secrets: secrets) {
                copied.append(s)
            }
            try queueStore.remove(queued)
        }
        return copied
    }
}
