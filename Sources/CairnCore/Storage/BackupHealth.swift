import Foundation

/// Whether backups are really getting where they should. A backup folder that
/// vanishes doesn't fail a backup (it waits on this computer), so without this
/// nobody would notice.
public struct BackupHealth: Equatable, Sendable {
    public var folder: URL
    public var isDefaultFolder: Bool
    public var available: Bool
    /// Folders that look like the missing one, renamed.
    public var lookAlikes: [String] = []
    /// Snapshots waiting on this computer, and when the oldest was made.
    public var waiting = 0
    public var waitingSince: Date?
    /// This computer's newest backup, wherever it is.
    public var lastBackup: Date?
    /// Automatic backups are on, and the tool they run still exists.
    public var automatic = false
    public var toolMissing = false

    public init(folder: URL, isDefaultFolder: Bool, available: Bool) {
        self.folder = folder
        self.isDefaultFolder = isDefaultFolder
        self.available = available
    }

    /// Looks at the folder and the queue. Read-only, and it never connects a share.
    /// Can take a moment on a slow NAS: call it off the main thread.
    public static func check(_ run: BackupRun, device: String, automatic: Bool, tool: String?) -> BackupHealth {
        var h = BackupHealth(folder: run.folder, isDefaultFolder: run.isDefaultFolder, available: run.folderIsAvailable())
        if !h.available { h.lookAlikes = NASAutoMount.lookAlikes(of: run.folder) }
        let queued = run.queueStore.list(device: device)
        h.waiting = queued.count
        h.waitingSince = queued.last?.info.created
        h.lastBackup = run.newest(device: device)?.snapshot.info.created
        h.automatic = automatic
        h.toolMissing = tool.map { !FileManager.default.isExecutableFile(atPath: $0) } ?? false
        return h
    }

    /// A NAS that's out of reach for a day is normal for a laptop; longer isn't.
    static let patience: TimeInterval = 24 * 3600
    static let staleDays = 14

    public func notices(now: Date = Date()) -> [Notice] {
        var out: [Notice] = []
        let path = BackupFolder.displayPath(folder)
        let backups = "\(waiting) backup\(waiting == 1 ? "" : "s")"
        let wait = waiting == 0 ? "" : " \(backups) \(waiting == 1 ? "is" : "are") waiting on this computer and will copy over once the folder is back."
        if !available {
            if let first = lookAlikes.first {
                let shown = first.count > 60 ? String(first.prefix(60)) + "…" : first
                out.append(Notice(id: "folder-renamed", level: .warning, title: "Your backup folder was renamed or moved",
                                  detail: "\(path) isn’t there, but “\(shown)” is next to it. A sync app may have renamed it. Rename it back to \(folder.lastPathComponent), or choose the new folder in Settings.\(wait)"))
            } else {
                let long = waitingSince.map { now.timeIntervalSince($0) > Self.patience } ?? false
                out.append(Notice(id: "folder-missing", level: long ? .warning : .note,
                                  title: long ? "Backups haven’t reached your backup folder for over a day" : "Your backup folder isn’t connected",
                                  detail: "Cairn can’t find \(path). If it’s on a NAS, check that you’re on its network or VPN.\(wait)"))
            }
        } else if waiting > 0 {
            out.append(Notice(id: "waiting", level: .note, title: "\(backups) waiting to copy over",
                              detail: "The backup folder is back. The next backup copies \(waiting == 1 ? "it" : "them") over, or use Back Up Now."))
        }
        if automatic, toolMissing {
            out.append(Notice(id: "tool-missing", level: .warning, title: "Automatic backups aren’t running",
                              detail: "Cairn was moved or deleted since you turned them on. Turn automatic backups off and on again in Settings."))
        }
        if !automatic, let last = lastBackup {
            let days = Int(now.timeIntervalSince(last) / 86_400)
            if days >= Self.staleDays {
                out.append(Notice(id: "stale", level: .note, title: "Your last backup was \(days) days ago",
                                  detail: "Back up now, or turn on automatic backups in Settings."))
            }
        }
        return out
    }
}
