import Foundation

/// One backup, as `cairn backup` and the auto-backup runs do it: scan, save a
/// snapshot if anything changed (keeping last time's unchecked items unchecked),
/// and with sync on, publish this computer's changes. Read-only on the computer.
public enum BackupJob {
    public struct Result: Sendable {
        public var outcome: BackupRun.Outcome
        /// Lines worth printing or logging, in order. With `auto`, only when something happened.
        public var lines: [String]
        /// Problems worth showing on stderr (scanner warnings only when not `auto`).
        public var problems: [String]
        /// Changes from other computers waiting to be applied (sync on only).
        public var syncWaiting: Int
    }

    /// On Linux, after an automatic run: a notification when a snapshot was saved
    /// or queued, and when changes from other computers are waiting.
    public static func notify(_ result: Result, folder: URL, using runner: CommandRunner = ProcessRunner(policy: .notifications)) {
        #if !os(macOS)
        DesktopNotification.backup(result.outcome, folder: folder)?.send(using: runner)
        DesktopNotification.syncWaiting(result.syncWaiting)?.send(using: runner)
        #endif
    }

    /// On Linux, when an automatic run fails.
    public static func notifyFailure(_ error: Error, using runner: CommandRunner = ProcessRunner(policy: .notifications)) {
        #if !os(macOS)
        DesktopNotification.backupFailed(error.localizedDescription).send(using: runner)
        #endif
    }

    public static func run(folder: URL, auto: Bool, force: Bool = false, now: Date = Date()) throws -> Result {
        var backup = BackupRun(folder: folder)
        backup.connectFirst()
        let report = SetupScanner().scan()
        let scan = BackupRun.keepingUnseen(report.manifest, from: backup.previousManifest(device: report.manifest.device.name),
                                           offline: !backup.folderIsAvailable())
        let previous = backup.previousExclusions(device: scan.device.name)
        let captured = Set(VaultStore.readSecrets(in: folder, device: scan.device.name).secrets.keys)
        let (manifest, excluded) = BackupRun.select(scan, excluding: previous,
                                                    hasVault: VaultStore.exists(in: folder), captured: captured)
        let result = try backup.run(manifest, excluded: excluded, trigger: auto ? .auto : .manual, force: force)

        let stamp = auto ? "[\(ISO8601DateFormatter().string(from: now))] " : ""
        var lines: [String] = []
        var problems: [String] = auto ? [] : report.warnings.map { "warning: \($0)" }
        switch result.connected {
        case .connected(let share): lines.append("\(stamp)Connected \(share).")
        case .failed(let share, let why): problems.append("Couldn't connect \(share): \(why)")
        case .folderMissing(let share, let missing, let found):
            problems.append(NASAutoMount.missingFolderMessage(share: share, folder: missing, lookAlikes: found))
        case .unreachable, .nothingToDo: break
        }
        for s in result.flushed { lines.append("\(stamp)Copied queued snapshot \(s.id) to \(BackupFolder.displayPath(folder))") }
        switch result.outcome {
        case .saved(let s):
            lines.append("\(stamp)Saved snapshot \(s.id) (\(s.info.summary)) in \(BackupFolder.displayPath(s.url))")
            if !result.pruned.removed.isEmpty {
                lines.append("\(stamp)Removed \(result.pruned.removed.count) old snapshot\(result.pruned.removed.count == 1 ? "" : "s") to stay within the limit.")
            }
        case .queued(let s):
            lines.append("\(stamp)\(BackupFolder.displayPath(folder)) isn't available; queued snapshot \(s.id) until it's back.")
        case .unchanged(let s):
            if !auto { lines.append("No changes since snapshot \(s.id).") }
        }

        // With sync on, share this computer's changes too (writes only this
        // computer's sync files; changes from others wait to be applied).
        var waiting = 0
        let local = SyncLocal()
        let mode = local.mode()
        let store = SyncStore(root: local.syncRoot(mode: mode, backupFolder: folder), me: try? local.identity().deviceID)
        let device = report.manifest.device
        if store.config(device: device.name).enabled, mode == .direct || backup.folderIsAvailable() {
            let run = SyncRun(store: store, device: device, identity: try? local.identity(), trusted: local.trust().ids)
            let plan = run.plan(local: scan, secrets: VaultStore.readSecrets(in: folder, device: device.name))
            // Count what this computer can take, as the app does: on Linux, not a Mac's App Store apps.
            waiting = applicable(plan.incoming, store: store, device: device)
            do {
                try run.publish(plan)
                if !plan.outgoing.isEmpty || !auto {
                    var waitingText = ""
                    if waiting > 0 {
                        waitingText = "; \(waiting) waiting from your other computers"
                            + (waiting < plan.incoming.count ? " (\(plan.incoming.count - waiting) more don't apply here)." : ".")
                    }
                    lines.append("\(stamp)Sync: published \(plan.outgoing.count) change(s)" + (waitingText.isEmpty ? "." : waitingText))
                }
            } catch {
                problems.append("\(stamp)sync: \(error.localizedDescription)")
            }
        }
        return Result(outcome: result.outcome, lines: lines, problems: problems, syncWaiting: waiting)
    }

    /// Incoming changes this computer can apply: all on a Mac, `SyncApplicability.forLinux` on Linux.
    static func applicable(_ incoming: [SyncIncoming], store: SyncStore, device: Device) -> Int {
        guard device.os == "linux", !incoming.isEmpty else { return incoming.count }
        let os = Dictionary(store.devices().map { ($0.info.name, $0.info.os) }, uniquingKeysWith: { a, _ in a })
        return SyncApplicability.forLinux(incoming, device: device, os: { os[$0] }).apply.count
    }
}
