import Foundation

/// A desktop notification from Cairn on Linux, sent to GNOME Shell's
/// org.gtk.Notifications over D-Bus with `gdbus`, so it works from runs with
/// no window (the auto-backup timer) as well as from the app. GNOME shows it
/// as Cairn's, with Cairn's icon, and lists it under Cairn in Settings →
/// Notifications, where the user can turn Cairn's notifications off.
public struct DesktopNotification: Equatable, Sendable {
    public static let appID = "dev.cairn.Cairn"

    /// Same id replaces the earlier one (one "backup" notification, not a pile).
    public var id: String
    public var title: String
    public var body: String

    public init(id: String, title: String, body: String) {
        self.id = id
        self.title = title
        self.body = body
    }

    /// A GVariant text string: single-quoted, with backslashes and quotes escaped.
    static func variantString(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    public var command: Command {
        Command("gdbus", ["call", "--session", "--dest", "org.gtk.Notifications", "--object-path", "/org/gtk/Notifications",
                          "--method", "org.gtk.Notifications.AddNotification", Self.appID, id,
                          "{'title': <\(Self.variantString(title))>, 'body': <\(Self.variantString(body))>}"])
    }

    /// Sends it. Never throws: no notification (no desktop session, no gdbus) isn't a failure.
    @discardableResult
    public func send(using runner: CommandRunner = ProcessRunner(policy: .notifications)) -> Bool {
        (try? runner.run(command))?.exitCode == 0
    }

    // MARK: Cairn's notifications

    /// After an automatic backup: saved, queued, or nothing (unchanged).
    public static func backup(_ outcome: BackupRun.Outcome, folder: URL) -> DesktopNotification? {
        switch outcome {
        case .saved(let s):
            let body = s.info.parent == nil
                ? "The first backup of this computer is in \(BackupFolder.displayPath(folder))."
                : "Changes since the last backup: \(BackupMessages.summary(s.info.summary))."
            return DesktopNotification(id: "backup", title: "Cairn backed up this computer", body: body)
        case .queued:
            return DesktopNotification(id: "backup", title: "Cairn backed up this computer",
                                       body: BackupMessages.describe(outcome, folder: folder))
        case .unchanged:
            return nil
        }
    }

    public static func backupFailed(_ why: String) -> DesktopNotification {
        DesktopNotification(id: "backup", title: "Automatic backup failed", body: why)
    }

    public static func syncWaiting(_ count: Int) -> DesktopNotification? {
        guard count > 0 else { return nil }
        return DesktopNotification(id: "sync", title: "Changes from your other computers",
                                   body: "\(count) change\(count == 1 ? "" : "s") to review. Open Cairn and choose Sync to see \(count == 1 ? "it" : "them").")
    }

    public static func updateAvailable(_ version: String) -> DesktopNotification {
        DesktopNotification(id: "update", title: "Cairn \(version) is available", body: "Open Cairn to update.")
    }
}
