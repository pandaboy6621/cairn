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
}
