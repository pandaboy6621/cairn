import Foundation

/// Where GNOME (gvfs) mounts a network address on disk, so a folder picked as
/// `smb://server/share/Backups` can be used as an ordinary path:
/// `/run/user/<uid>/gvfs/smb-share:server=server,share=share/Backups`.
/// The reverse of SyncFolder.gvfsShare.
public enum GvfsPath {
    public static func local(forURI uri: String, uid: UInt32 = getuid()) -> String? {
        guard let url = URL(string: uri), let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "file" { return url.path }
        guard let host = url.host, !host.isEmpty else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map { String($0).removingPercentEncoding ?? String($0) }
        var mount: String
        var rest: ArraySlice<String>
        switch scheme {
        case "smb":
            guard let share = parts.first else { return nil }
            mount = "smb-share:server=\(host.lowercased()),share=\(share.lowercased())"
            rest = parts.dropFirst()
        case "sftp", "ftp", "dav", "davs", "afp":
            mount = "\(scheme):host=\(host)"
            if let port = url.port { mount += ",port=\(port)" }
            rest = parts[...]
        default:
            return nil
        }
        if let user = url.user, !user.isEmpty { mount += ",user=\(user)" }
        return (["/run/user/\(uid)/gvfs/\(mount)"] + rest).joined(separator: "/")
    }

    /// A gvfs path on a share that's also mounted by the kernel (an /etc/fstab
    /// cifs mount, much faster than gvfs): the same folder through that mount.
    /// `mounts` is /proc/mounts' text. Anything else comes back unchanged.
    public static func preferKernelMount(_ path: String, mounts: String) -> String {
        guard let r = path.range(of: "/gvfs/"),
              let share = SyncFolder.gvfsShare(path), share.hasPrefix("smb://"),
              let url = URL(string: share), let host = url.host?.lowercased() else { return path }
        let shareName = url.path.split(separator: "/").first.map { $0.lowercased() } ?? ""
        let after = path[r.upperBound...]
        let rest = after.split(separator: "/", maxSplits: 1).dropFirst().first.map(String.init)
        for line in mounts.split(separator: "\n") {
            let f = line.split(separator: " ")
            guard f.count >= 3, f[2] == "cifs" || f[2] == "smb3" else { continue }
            let source = f[0].lowercased().replacingOccurrences(of: "\\040", with: " ")
            let point = String(f[1]).replacingOccurrences(of: "\\040", with: " ")
            if source == "//\(host)/\(shareName)" {
                return rest.map { point + "/" + $0 } ?? point
            }
        }
        return path
    }

    /// /proc/mounts' text. Read with FileHandle: procfs files report size 0, which
    /// String(contentsOfFile:) can take at its word and return nothing.
    public static func procMounts() -> String {
        guard let h = FileHandle(forReadingAtPath: "/proc/mounts") else { return "" }
        defer { try? h.close() }
        return String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    }
}
