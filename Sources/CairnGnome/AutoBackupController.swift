import CairnCore
import Foundation

/// Preferences' "Back up automatically": systemd user units (SystemdAutoBackup)
/// that run a backup daily, after login and after changes.
extension MainView {
    /// The command the timer runs: the AppImage or this program with `--backup`,
    /// or the .deb's `cairn backup --auto`. Both use the backup folder set at the time.
    static var autoBackupCommand: [String] {
        switch LinuxInstall.current() {
        case .appImage(let file): return [file.path, "--backup"]
        case .deb: return ["/usr/bin/cairn", "backup", "--auto"]
        case .source:
            let me = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]
            return [me, "--backup"]
        }
    }

    func setAutoBackup(_ on: Bool) {
        let command = Self.autoBackupCommand
        Task.detached {
            let units = SystemdAutoBackup()
            var problem: String?
            do {
                if on { try units.install(command: command) } else { try units.remove() }
            } catch {
                problem = error.localizedDescription
            }
            let now = units.status != nil
            onMainLoop {
                autoBackupOn = now
                toastText = problem.map { "Couldn't change automatic backups: \($0)" }
                    ?? (now ? "Automatic backups are on" : "Automatic backups are off")
                toast.signal()
            }
        }
    }
}
