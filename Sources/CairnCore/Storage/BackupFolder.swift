import Foundation

/// A backup manifest found on disk.
public struct BackupFile: Equatable, Sendable, Identifiable {
    public var url: URL
    public var deviceName: String
    public var created: Date
    /// Included items (packages, apps, settings, plus the Dock and display layouts).
    public var itemCount: Int
    /// Set when this is a snapshot (`snapshots/<device>/<id>/manifest.yaml`).
    public var snapshotID: String? = nil

    public var id: URL { url }
    /// The file's name, or `Snapshot <id>` for a snapshot (whose file is always manifest.yaml).
    public var fileName: String { snapshotID.map { "Snapshot \($0)" } ?? url.lastPathComponent }
}

/// Where backups are saved by default, and finding the ones already there. Read-only
/// except for `ensureExists`, which only creates the app's own folder.
public enum BackupFolder {
    /// `~/Library/Application Support/Cairn/Backups`.
    public static var defaultURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Cairn/Backups", isDirectory: true)
    }

    public static func ensureExists(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// `cairn-<device>-<yyyy-MM-dd-HHmmss>.yaml`: sortable, and two backups a minute
    /// apart never collide.
    public static func fileName(device: String, date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let safe = device.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }
        return "cairn-\(String(safe))-\(f.string(from: date)).yaml"
    }

    public static func isBackupFile(_ url: URL) -> Bool {
        ["yaml", "yml"].contains(url.pathExtension.lowercased())
    }

    /// Valid Cairn manifests directly inside `folder`, plus its snapshots, newest
    /// first. Files that aren't manifests (or are from a newer schema) are skipped.
    public static func list(in folder: URL) -> [BackupFile] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let snapshots = SnapshotStore(root: folder).list().compactMap { s -> BackupFile? in
            guard var file = read(s.manifestURL) else { return nil }
            file.snapshotID = s.id
            file.created = s.info.created
            return file
        }
        return (urls.filter(isBackupFile).compactMap(read) + snapshots).sorted {
            ($0.created, $0.fileName) > ($1.created, $1.fileName)
        }
    }

    public static func read(_ url: URL) -> BackupFile? {
        guard let m = try? ManifestCoder.read(from: url) else { return nil }
        return BackupFile(url: url, deviceName: m.device.name, created: m.created, itemCount: includedCount(m))
    }

    static func includedCount(_ m: Manifest) -> Int {
        m.packages.filter(\.include).count + m.apps.filter(\.include).count + m.settings.filter(\.include).count
            + m.shares.filter(\.include).count + m.dotfiles.filter(\.include).count + m.fonts.filter(\.include).count + (m.layout.dock?.include == true ? 1 : 0) + (m.layout.displays?.include == true ? 1 : 0)
            + (m.layout.wallpaper?.include == true ? 1 : 0) + (m.layout.taskbar?.include == true ? 1 : 0)
    }

    /// `/Users/x/Library/...` → `~/Library/...` for display.
    /// Linux's Foundation takes the default folder from `$HOME` but `NSHomeDirectory()`
    /// from the user database; in a container or under sudo they can differ, so both count.
    public static func displayPath(_ url: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let path = url.path
        if let network = networkName(path) ?? mountedShareName(path, mounts: mountsText()) { return network }
        for home in [NSHomeDirectory(), environment["HOME"] ?? ""] where !home.isEmpty && home != "/" {
            let h = home.hasSuffix("/") ? String(home.dropLast()) : home
            if path.hasPrefix(h + "/") { return "~" + path.dropFirst(h.count) }
        }
        return path
    }

    /// A folder on a share GNOME mounted (`/run/user/1000/gvfs/smb-share:server=nas.local,share=home/Backups`)
    /// in words: "home/Backups on nas.local". Nil for an ordinary folder.
    static func networkName(_ path: String) -> String? {
        guard let r = path.range(of: "/gvfs/") else { return nil }
        let after = path[r.upperBound...]
        let mount = after.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        let rest = after.split(separator: "/", maxSplits: 1).dropFirst().first.map(String.init)
        guard let colon = mount.firstIndex(of: ":") else { return nil }
        var fields: [String: String] = [:]
        for part in mount[mount.index(after: colon)...].split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { fields[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
        }
        guard let server = fields["server"] ?? fields["host"] else { return nil }
        let inside = ([fields["share"]] + [rest]).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "/")
        return inside.isEmpty ? server : "\(inside) on \(server)"
    }

    static func mountsText() -> String {
        #if os(Linux)
        return GvfsPath.procMounts()
        #else
        return ""
        #endif
    }

    /// A folder inside a kernel SMB mount (`//nas.local/home` on /mnt/nas-home):
    /// "home/Backups on nas.local". Nil otherwise.
    static func mountedShareName(_ path: String, mounts: String) -> String? {
        var best: (point: String, server: String, share: String)?
        for line in mounts.split(separator: "\n") {
            let f = line.split(separator: " ")
            guard f.count >= 3, f[2] == "cifs" || f[2] == "smb3", f[0].hasPrefix("//") else { continue }
            let point = String(f[1]).replacingOccurrences(of: "\\040", with: " ")
            guard path == point || path.hasPrefix(point + "/") else { continue }
            let parts = f[0].dropFirst(2).split(separator: "/", maxSplits: 1).map { String($0).replacingOccurrences(of: "\\040", with: " ") }
            guard let server = parts.first else { continue }
            if best == nil || point.count > best!.point.count { best = (point, server, parts.count > 1 ? parts[1] : "") }
        }
        guard let b = best else { return nil }
        let inside = ([b.share] + [String(path.dropFirst(b.point.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))])
            .filter { !$0.isEmpty }.joined(separator: "/")
        return inside.isEmpty ? b.server : "\(inside) on \(b.server)"
    }
}
