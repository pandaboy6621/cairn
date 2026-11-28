import Foundation

/// Automatic backups on Linux, with systemd's per-user units in
/// ~/.config/systemd/user (never system-wide, no password):
///
/// - `dev.cairn.auto-backup.service` runs one backup (`cairn backup --auto`, or
///   the app's `--backup`), which saves a snapshot only if something changed.
/// - `dev.cairn.auto-backup.timer` starts it daily and a few minutes after login.
/// - `dev.cairn.auto-backup.path` watches the files Cairn reads and starts
///   `dev.cairn.auto-backup-soon.timer`, which runs the backup 10 minutes later.
///   Starting that timer again while it waits does nothing, so a burst of
///   changes (a big install, many settings) becomes one backup.
public struct SystemdAutoBackup: Sendable {
    public static let name = "dev.cairn.auto-backup"
    public static let units = ["\(name).service", "\(name).timer", "\(name).path", "\(name)-soon.timer"]
    /// Started by `on`: the daily/login timer and the file watcher.
    static let enabled = ["\(name).timer", "\(name).path"]
    public static let delayMinutes = 10

    public var home: URL
    var runner: CommandRunner

    public init(home: URL = URL(fileURLWithPath: NSHomeDirectory()),
                runner: CommandRunner = ProcessRunner(policy: .systemdUser)) {
        self.home = home
        self.runner = runner
    }

    public var unitFolder: URL { home.appendingPathComponent(".config/systemd/user") }
    public var logURL: URL { home.appendingPathComponent(".local/state/cairn/auto-backup.log") }

    /// What the watcher reacts to: the user's settings database, installed packages
    /// (dpkg, flatpak), software sources, and the config files Cairn backs up.
    /// Snaps change their state file too often to watch; the daily run covers them.
    public func watchedPaths() -> [String] {
        let h = home.path
        return ["\(h)/.config/dconf/user", "/var/lib/dpkg/status",
                "\(h)/.local/share/flatpak/.changed", "/var/lib/flatpak/.changed",
                "/etc/apt/sources.list.d"]
            + Dotfiles.known.map { h + "/" + $0.path.dropFirst(2) }
    }

    // MARK: Units

    /// systemd's quoting for one ExecStart argument.
    static func quote(_ arg: String) -> String {
        let escaped = arg.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "%", with: "%%").replacingOccurrences(of: "$", with: "$$")
        return "\"\(escaped)\""
    }

    /// The four unit files, by name. `command` is the backup command, e.g.
    /// `[/usr/bin/cairn, backup, --auto, --to, <folder>]`.
    public func unitFiles(command: [String]) -> [String: String] {
        let n = Self.name
        let header = "# Made by Cairn. Remove with: cairn autobackup off (or Cairn's Preferences).\n"
        let service = header + """
            [Unit]
            Description=Cairn automatic backup

            [Service]
            Type=oneshot
            ExecStart=\(command.map(Self.quote).joined(separator: " "))
            Nice=10
            IOSchedulingClass=idle
            StandardOutput=append:\(logURL.path)
            StandardError=append:\(logURL.path)

            """
        let timer = header + """
            [Unit]
            Description=Cairn automatic backup, daily and after login

            [Timer]
            OnStartupSec=5min
            OnCalendar=daily
            Persistent=true
            RandomizedDelaySec=15min
            Unit=\(n).service

            [Install]
            WantedBy=timers.target

            """
        let soon = header + """
            [Unit]
            Description=Cairn automatic backup, shortly after a change

            [Timer]
            OnActiveSec=\(Self.delayMinutes)min
            RemainAfterElapse=false
            Unit=\(n).service

            """
        let path = header + """
            [Unit]
            Description=Cairn automatic backup: watch the files Cairn backs up

            [Path]
            \(watchedPaths().map { "PathChanged=\($0)" }.joined(separator: "\n"))
            Unit=\(n)-soon.timer

            [Install]
            WantedBy=paths.target

            """
        return ["\(n).service": service, "\(n).timer": timer, "\(n)-soon.timer": soon, "\(n).path": path]
    }

    // MARK: On, off, status

    public func install(command: [String]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: unitFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        for (name, text) in unitFiles(command: command) {
            try text.write(to: unitFolder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try systemctl(["daemon-reload"])
        try systemctl(["enable", "--now"] + Self.enabled)
    }

    public func remove() throws {
        _ = try? systemctl(["disable", "--now"] + Self.enabled)
        _ = try? systemctl(["stop", "\(Self.name)-soon.timer"])
        for name in Self.units { try? FileManager.default.removeItem(at: unitFolder.appendingPathComponent(name)) }
        try systemctl(["daemon-reload"])
    }

    public struct Status: Equatable, Sendable {
        /// The backup command in the service file.
        public var command: [String]
        public var folder: String?
    }

    /// What the installed units do, or nil when auto-backup is off (no service file).
    public var status: Status? {
        guard let text = try? String(contentsOf: unitFolder.appendingPathComponent("\(Self.name).service"), encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("ExecStart=") }) else { return nil }
        let args = Self.unquote(String(line.dropFirst("ExecStart=".count)))
        let folder = args.firstIndex(of: "--to").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        return Status(command: args, folder: folder)
    }

    /// The arguments of an ExecStart line written by `quote`.
    static func unquote(_ line: String) -> [String] {
        var args: [String] = []
        var current = ""
        var inQuotes = false
        var chars = line.makeIterator()
        while let c = chars.next() {
            if inQuotes {
                if c == "\\", let next = chars.next() { current.append(next) }
                else if c == "\"" { inQuotes = false; args.append(current); current = "" }
                else { current.append(c) }
            } else if c == "\"" {
                inQuotes = true
            }
        }
        return args.map { $0.replacingOccurrences(of: "%%", with: "%").replacingOccurrences(of: "$$", with: "$") }
    }

    /// When the last automatic backup ran and what it wrote, from the end of its log.
    public func lastLogLine() -> String? {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return nil }
        return text.split(separator: "\n").last.map(String.init)
    }

    func systemctl(_ args: [String]) throws {
        let r = try runner.run(Command("systemctl", ["--user"] + args))
        guard r.exitCode == 0 else {
            throw SystemdError(message: r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public struct SystemdError: Error, LocalizedError {
        public var message: String
        public var errorDescription: String? { "systemd: \(message)" }
    }
}
