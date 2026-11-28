import CairnCore
import Foundation

/// `cairn-gnome --backup`: one automatic backup without a window, for the
/// systemd timer when Cairn is an AppImage. Same as `cairn backup --auto`.
enum AutoBackupRun {
    static func run() -> Int32 {
        setvbuf(stdout, nil, _IOLBF, 0)
        do {
            let folder = AppFolder.backupFolder
            let result = try BackupJob.run(folder: folder, auto: true)
            BackupJob.notify(result, folder: folder)
            result.lines.forEach { print($0) }
            result.problems.forEach { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
            return 0
        } catch {
            BackupJob.notifyFailure(error)
            FileHandle.standardError.write(Data("[\(ISO8601DateFormatter().string(from: Date()))] Backup failed: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }
}
