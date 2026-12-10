import Foundation

/// Puts the `cairn` command on the user's PATH: a symlink to the `cairn` inside
/// Cairn.app, so it follows the app as it updates itself. No admin rights: the link
/// goes in `~/.local/bin` when the shell already uses it, else `/usr/local/bin` when
/// that's writable, else `~/.local/bin` plus one PATH line in the shell's login file.
public struct CLIInstaller: Sendable {
    public var home: URL
    /// The login shell, e.g. `/bin/zsh`.
    public var shell: String
    /// `/usr/local/bin`; injectable for tests.
    public var systemBin: URL
    /// `/etc/paths`; injectable for tests.
    public var etcPaths: URL

    public init(home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
                shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
                systemBin: URL = URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
                etcPaths: URL = URL(fileURLWithPath: "/etc/paths")) {
        self.home = home
        self.shell = shell
        self.systemBin = systemBin
        self.etcPaths = etcPaths
    }

    /// The setting that lets the app install and repair the command by itself (on unless turned off).
    public static let autoInstallKey = "installCLI"
    public static let marker = "# Added by Cairn: the cairn command"
    static let pathLine = "export PATH=\"$HOME/.local/bin:$PATH\""

    var localBin: URL { home.appendingPathComponent(".local/bin", isDirectory: true) }

    /// Login and rc files the shell may read, in the order a PATH line is looked for.
    var shellFiles: [URL] {
        [".zprofile", ".zshrc", ".bash_profile", ".bashrc", ".profile"].map { home.appendingPathComponent($0) }
    }

    /// The file a PATH line goes in for this shell.
    var loginFile: URL {
        let name = (shell as NSString).lastPathComponent
        return home.appendingPathComponent(name == "zsh" ? ".zprofile" : name == "bash" ? ".bash_profile" : ".profile")
    }

    public struct Plan: Equatable, Sendable {
        public var folder: URL
        /// A line to add to a shell file so the folder is on PATH, if it isn't already.
        public var pathLine: (file: URL, line: String)?
        public static func == (a: Plan, b: Plan) -> Bool {
            a.folder == b.folder && a.pathLine?.file == b.pathLine?.file && a.pathLine?.line == b.pathLine?.line
        }
    }

    /// Where the link goes and whether the shell needs telling.
    public func plan() -> Plan {
        if mentionsLocalBin() { return Plan(folder: localBin) }
        let fm = FileManager.default
        let paths = (try? String(contentsOf: etcPaths, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        if paths.contains(systemBin.path), fm.isWritableFile(atPath: systemBin.path) { return Plan(folder: systemBin) }
        return Plan(folder: localBin, pathLine: (loginFile, Self.pathLine))
    }

    func mentionsLocalBin() -> Bool {
        shellFiles.contains { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
            return text.split(separator: "\n").contains { line in
                let l = line.trimmingCharacters(in: .whitespaces)
                return !l.hasPrefix("#") && l.contains("PATH") && (l.contains(".local/bin") )
            }
        }
    }

    public enum State: Equatable, Sendable {
        case notInstalled
        /// A link in `folder` to `target`. `broken` when the target is gone (the app moved).
        case installed(link: URL, target: String, broken: Bool)
        /// Something else called `cairn` is already there; Cairn leaves it alone.
        case taken(URL)
    }

    /// Whether `cairn` is set up, looking where `plan()` would put it and the other candidates.
    public func state() -> State {
        let fm = FileManager.default
        var taken: URL?
        for folder in [plan().folder, localBin, systemBin] {
            let link = folder.appendingPathComponent("cairn")
            if let target = try? fm.destinationOfSymbolicLink(atPath: link.path) {
                if Self.isCairnApp(target) {
                    return .installed(link: link, target: target, broken: !fm.fileExists(atPath: target))
                }
                taken = taken ?? link
            } else if fm.fileExists(atPath: link.path) {
                taken = taken ?? link
            }
        }
        return taken.map(State.taken) ?? .notInstalled
    }

    /// A path to the `cairn` inside a Cairn.app.
    public static func isCairnApp(_ target: String) -> Bool {
        target.hasSuffix("/Cairn.app/Contents/MacOS/cairn")
    }

    public enum InstallError: LocalizedError {
        case taken(String)
        public var errorDescription: String? {
            switch self {
            case .taken(let p): return "\(p) already exists and isn't Cairn's, so it was left alone."
            }
        }
    }

    public struct Installed: Equatable, Sendable {
        public var link: URL
        /// The shell file a PATH line was added to; new Terminal windows pick it up.
        public var addedPathTo: URL?
    }

    /// Links `cairn` to `target` (an app's `Contents/MacOS/cairn`), replacing an older
    /// link to a Cairn.app, and adds the PATH line if needed.
    @discardableResult
    public func install(target: URL) throws -> Installed {
        let fm = FileManager.default
        let p = plan()
        if case .installed(let old, _, _) = state(), old.deletingLastPathComponent() != p.folder {
            try? fm.removeItem(at: old) // moving it to where the shell looks now
        }
        try fm.createDirectory(at: p.folder, withIntermediateDirectories: true)
        let link = p.folder.appendingPathComponent("cairn")
        if let existing = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            guard Self.isCairnApp(existing) else { throw InstallError.taken(link.path) }
            try fm.removeItem(at: link)
        } else if fm.fileExists(atPath: link.path) {
            throw InstallError.taken(link.path)
        }
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        if let (file, line) = p.pathLine { try appendLine(line, to: file) }
        return Installed(link: link, addedPathTo: p.pathLine?.file)
    }

    /// Removes Cairn's link and the PATH line it added. Anything else stays.
    public func remove() throws {
        if case .installed(let link, _, _) = state() { try FileManager.default.removeItem(at: link) }
        for file in shellFiles {
            guard let text = try? String(contentsOf: file, encoding: .utf8), text.contains(Self.marker) else { continue }
            var lines = text.components(separatedBy: "\n")
            if let i = lines.firstIndex(of: Self.marker) {
                lines.remove(at: i)
                if i < lines.count, lines[i].contains(".local/bin") { lines.remove(at: i) }
            }
            try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }

    func appendLine(_ line: String, to file: URL) throws {
        let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if existing.contains(Self.marker) { return }
        let sep = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        try (existing + sep + "\n" + Self.marker + "\n" + line + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    /// What the app does on launch: install, or repair a link whose app moved, unless
    /// the setting is off or something else owns the name.
    public func autoInstall(app: URL?, enabled: Bool) -> Installed? {
        guard enabled, let app else { return nil }
        let target = app.appendingPathComponent("Contents/MacOS/cairn")
        guard FileManager.default.isExecutableFile(atPath: target.path) else { return nil }
        switch state() {
        case .notInstalled: return try? install(target: target)
        case .installed(_, _, let broken) where broken: return try? install(target: target)
        case .installed, .taken: return nil
        }
    }

    public static var autoInstallEnabled: Bool {
        AppFolder.defaults?.object(forKey: autoInstallKey) as? Bool ?? true
    }
}
