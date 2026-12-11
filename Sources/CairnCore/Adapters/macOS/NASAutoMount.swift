import Foundation

/// Reconnects the NAS share the backup folder is on, before a backup, when the NAS
/// answers. Works anywhere the NAS's address does: at home, or away through a VPN
/// (WireGuard, Twingate, Teleport). Off unless turned on in Settings or with
/// `cairn nas on`.
///
/// Reachability is a quick connection to the share's file-sharing port (445 for
/// SMB) rather than a ping: it's what mounting needs, and some VPNs don't carry
/// ping. Mounting goes through macOS with no sign-in window; the password comes from
/// the Keychain (saved the first time the share was connected in Finder or Cairn)
/// and Cairn never sees it.
public enum NASAutoMount {
    /// Settings shared by the app, `cairn` and the auto-backup agent.
    public static let enabledKey = "autoMountNAS"
    /// The share the backup folder was last seen on, e.g. `smb://me@nas.local/Home` (no password).
    public static let shareKey = "nasShare"
    /// Where that share was mounted, e.g. `/Volumes/Home`.
    public static let mountPathKey = "nasMountPath"

    public static var isEnabled: Bool {
        get { AppFolder.defaults?.bool(forKey: enabledKey) ?? false }
        set { AppFolder.set(newValue, forKey: enabledKey) }
    }

    /// A remembered share and where it mounts.
    public struct Remembered: Equatable, Sendable {
        public var address: String
        public var mountPath: String
        public init(address: String, mountPath: String) {
            self.address = address
            self.mountPath = mountPath
        }
    }

    public static var remembered: Remembered? {
        guard let d = AppFolder.defaults, let a = d.string(forKey: shareKey), let p = d.string(forKey: mountPathKey) else { return nil }
        return Remembered(address: a, mountPath: p)
    }

    /// The share to connect so `folder` appears: the remembered one if the folder
    /// lies under where it mounts, else the sync folder's share if it's this folder.
    public static func share(for folder: URL, remembered: Remembered?, syncFolder: SyncFolder?) -> String? {
        let path = folder.standardizedFileURL.path
        func under(_ root: String) -> Bool {
            let r = URL(fileURLWithPath: root).standardizedFileURL.path
            return path == r || path.hasPrefix(r + "/")
        }
        if let remembered, under(remembered.mountPath) { return remembered.address }
        if let syncFolder, let share = syncFolder.share, under(syncFolder.path) { return share }
        return nil
    }

    /// Host and port to check for a share address, or nil if it isn't one.
    public static func endpoint(_ address: String) -> (host: String, port: UInt16)? {
        guard let clean = SyncFolder.withoutPassword(address), let c = URLComponents(string: clean),
              let host = c.host, !host.isEmpty, let scheme = c.scheme else { return nil }
        if let port = c.port, let p = UInt16(exactly: port) { return (host, p) }
        switch scheme {
        case "smb", "cifs": return (host, 445)
        case "afp": return (host, 548)
        case "nfs": return (host, 2049)
        case "http": return (host, 80)
        case "https": return (host, 443)
        default: return nil
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// Off, already there, or the folder isn't on a known share.
        case nothingToDo
        /// The NAS didn't answer (not on its network, VPN off).
        case unreachable(String)
        case connected(String)
        case failed(String, String)
        /// The share is connected but the backup folder isn't on it: the folder was
        /// renamed or moved. Carries the share, the folder and any look-alike folders
        /// next to where it should be (a sync app's "Cairn_conflict (1)", say).
        case folderMissing(String, URL, [String])
    }

    /// Folders next to `folder` whose names start with its name, like the copies or
    /// renames a sync app leaves ("Cairn 2", "Cairn_2026-12-6_conflict (1)").
    public static func lookAlikes(of folder: URL, fileManager: FileManager = .default) -> [String] {
        let name = folder.lastPathComponent
        let parent = folder.deletingLastPathComponent()
        guard let names = try? fileManager.contentsOfDirectory(atPath: parent.path) else { return [] }
        return names.filter { other in
            guard other.hasPrefix(name), let next = other.dropFirst(name.count).first,
                  !next.isLetter, !next.isNumber else { return false }
            var isDir: ObjCBool = false
            return fileManager.fileExists(atPath: parent.appendingPathComponent(other).path, isDirectory: &isDir) && isDir.boolValue
        }.sorted()
    }

    /// What to tell the user when the folder is missing from a connected share.
    public static func missingFolderMessage(share: String, folder: URL, lookAlikes: [String]) -> String {
        var text = "\(share) is connected, but \(folder.path) isn't there. It may have been renamed or moved"
        guard let first = lookAlikes.first else { return text + "." }
        let shown = first.count > 60 ? String(first.prefix(60)) + "…" : first
        text += ", perhaps by a sync app: found \"\(shown)\""
        if lookAlikes.count > 1 { text += " and \(lookAlikes.count - 1) more" }
        return text + " next to it. Rename it back to \(folder.lastPathComponent), or choose the new folder in Settings."
    }

    #if os(macOS)
    /// Remembers the share a reachable backup folder is on, for next time it's gone.
    public static func remember(folder: URL) {
        guard let share = NetworkShareMounter.share(containing: folder) else { return }
        let r = Remembered(address: share.address, mountPath: share.path.path)
        if remembered != r {
            AppFolder.set(r.address, forKey: shareKey)
            AppFolder.set(r.mountPath, forKey: mountPathKey)
        }
    }

    /// Connects the backup folder's share if it's missing, auto-mount is on and the NAS answers.
    public static func connectIfNeeded(_ folder: URL, enabled: Bool = isEnabled, timeout: TimeInterval = 30) -> Outcome {
        guard enabled, !FileManager.default.fileExists(atPath: folder.path),
              let address = share(for: folder, remembered: remembered, syncFolder: SyncLocal().folder()),
              let (host, port) = endpoint(address) else { return .nothingToDo }
        let shown = display(address)
        guard Reachability.answers(host: host, port: port) else { return .unreachable(shown) }
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        NetworkShareMounter.mount(address, allowUI: false) { box.set($0); done.signal() }
        guard done.wait(timeout: .now() + timeout) == .success, let result = box.get() else {
            return .failed(shown, "connecting took too long")
        }
        switch result {
        case .success: return FileManager.default.fileExists(atPath: folder.path)
            ? .connected(shown) : .folderMissing(shown, folder, lookAlikes(of: folder))
        case .failure(let error): return .failed(shown, error.localizedDescription)
        }
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<URL, Error>?
        func set(_ v: Result<URL, Error>) { lock.lock(); defer { lock.unlock() }; if value == nil { value = v } }
        func get() -> Result<URL, Error>? { lock.lock(); defer { lock.unlock() }; return value }
    }
    #endif

    /// The address without the user name, for logs and messages.
    public static func display(_ address: String) -> String {
        guard var c = URLComponents(string: address) else { return address }
        c.user = nil
        c.password = nil
        return c.string ?? address
    }
}
