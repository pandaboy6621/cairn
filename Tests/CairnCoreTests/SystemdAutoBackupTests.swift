import Foundation
import Testing
@testable import CairnCore

/// Linux auto-backup through systemd user units. A made-up home folder, and
/// systemctl recorded rather than run.
@Suite struct SystemdAutoBackupTests {
    final class Systemctl: CommandRunner, @unchecked Sendable {
        var calls: [[String]] = []
        func run(_ command: Command) throws -> CommandResult {
            guard CommandPolicy.systemdUser.allows(command) else { throw CommandError.blockedByPolicy(command.description) }
            calls.append([command.program] + command.arguments)
            return CommandResult()
        }
    }

    static func home() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func unitsRunTheBackupDailyAtLoginAndAfterChanges() {
        let units = SystemdAutoBackup(home: URL(fileURLWithPath: "/home/someone"), runner: Systemctl())
        let files = units.unitFiles(command: ["/usr/bin/cairn", "backup", "--auto"])
        #expect(Set(files.keys) == Set(SystemdAutoBackup.units))
        let service = files["dev.cairn.auto-backup.service"]!
        #expect(service.contains("ExecStart=\"/usr/bin/cairn\" \"backup\" \"--auto\""))
        #expect(service.contains("Type=oneshot") && service.contains("StandardOutput=append:/home/someone/.local/state/cairn/auto-backup.log"))
        let timer = files["dev.cairn.auto-backup.timer"]!
        #expect(timer.contains("OnCalendar=daily") && timer.contains("OnStartupSec=5min") && timer.contains("Persistent=true"))
        let path = files["dev.cairn.auto-backup.path"]!
        #expect(path.contains("PathChanged=/home/someone/.config/dconf/user"))
        #expect(path.contains("PathChanged=/var/lib/dpkg/status"))
        #expect(path.contains("PathChanged=/home/someone/.gitconfig"))
        #expect(path.contains("Unit=dev.cairn.auto-backup-soon.timer"))
        #expect(files["dev.cairn.auto-backup-soon.timer"]!.contains("OnActiveSec=10min"))
        // CAIRN_UNITS_OUT=<folder>: also write them there, to check with `systemd-analyze verify`.
        if let out = ProcessInfo.processInfo.environment["CAIRN_UNITS_OUT"] {
            for (name, text) in files { try? text.write(toFile: out + "/" + name, atomically: true, encoding: .utf8) }
        }
    }

    @Test func oddPathsSurviveQuoting() {
        let args = ["/home/some one/Apps/Cairn \"x\" 100%.AppImage", "--backup", "$HOME\\x"]
        let line = args.map(SystemdAutoBackup.quote).joined(separator: " ")
        #expect(SystemdAutoBackup.unquote(line) == args)
    }

    @Test func onWritesUnitsAndEnablesThemOffRemovesThem() throws {
        let home = try Self.home()
        defer { try? FileManager.default.removeItem(at: home) }
        let systemctl = Systemctl()
        let units = SystemdAutoBackup(home: home, runner: systemctl)
        #expect(units.status == nil)

        try units.install(command: ["/usr/bin/cairn", "backup", "--auto", "--to", "/mnt/nas/Cairn Backups"])
        #expect(units.status == .init(command: ["/usr/bin/cairn", "backup", "--auto", "--to", "/mnt/nas/Cairn Backups"],
                                      folder: "/mnt/nas/Cairn Backups"))
        #expect(systemctl.calls == [["systemctl", "--user", "daemon-reload"],
                                    ["systemctl", "--user", "enable", "--now", "dev.cairn.auto-backup.timer", "dev.cairn.auto-backup.path"]])
        let written = try FileManager.default.contentsOfDirectory(atPath: units.unitFolder.path)
        #expect(Set(written) == Set(SystemdAutoBackup.units))

        try units.remove()
        #expect(units.status == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: units.unitFolder.path).isEmpty)
        #expect(systemctl.calls.last == ["systemctl", "--user", "daemon-reload"])
    }

    @Test func onlyCairnsOwnUnits() {
        let p = CommandPolicy.systemdUser
        #expect(p.allows(Command("systemctl", ["--user", "enable", "--now", "dev.cairn.auto-backup.timer"])))
        #expect(p.allows(Command("systemctl", ["--user", "daemon-reload"])))
        #expect(!p.allows(Command("systemctl", ["--user", "enable", "ssh.service"])))
        #expect(!p.allows(Command("systemctl", ["enable", "dev.cairn.auto-backup.timer"]))) // system-wide
        #expect(!p.allows(Command("systemctl", ["--user", "mask", "dev.cairn.auto-backup.timer"])))
        #expect(!p.allows(Command("systemctl", ["--user", "enable"])))
    }

    @Test func lastLogLine() throws {
        let home = try Self.home()
        defer { try? FileManager.default.removeItem(at: home) }
        let units = SystemdAutoBackup(home: home, runner: Systemctl())
        #expect(units.lastLogLine() == nil)
        try FileManager.default.createDirectory(at: units.logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "[2026-11-28T10:00:00Z] Saved snapshot a\n[2026-11-28T11:00:00Z] Saved snapshot b\n".write(to: units.logURL, atomically: true, encoding: .utf8)
        #expect(units.lastLogLine() == "[2026-11-28T11:00:00Z] Saved snapshot b")
    }
}
