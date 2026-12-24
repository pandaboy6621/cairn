import ArgumentParser
import CairnCore
import Foundation

#if os(macOS)
private let commands: [ParsableCommand.Type] = [Scan.self, Diff.self, Backup.self, Snapshots.self, Health.self, AutoBackup.self, NASCommand.self, CLICommand.self, Restore.self,
                                                Dock.self, Displays.self, VaultCommand.self, SyncCommand.self, Export.self,
                                                UpdateCommand.self]
#else
// Linux: backing up (also automatically), restoring (through the setup kit), the vault, folder sync and exporting. The Mac layout commands are macOS-only.
private let commands: [ParsableCommand.Type] = [Scan.self, Diff.self, Backup.self, Snapshots.self, Health.self, LinuxAutoBackup.self, LinuxRestore.self, VaultCommand.self, SyncCommand.self, Export.self]
#endif

@main
struct CairnCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cairn",
        abstract: "Back up, restore, and sync a computer's setup (macOS; Linux backs up and restores).",
        version: Cairn.version,
        subcommands: commands
    )

    static func main() async {
        // Line-buffer stdout even into a pipe or log file, so progress shows up as
        // it happens (a long brew install otherwise looks like a hang).
        setvbuf(stdout, nil, _IOLBF, 0)
        await main(nil)
    }
}

#if os(macOS)
struct Restore: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Make this Mac match a backup. Dry run unless you pass --apply.",
        discussion: """
            Scans this Mac, then prints what would change to match the backup.
            With --apply it works in dependency order: the Command Line Tools (opens
            Apple's installer), Homebrew packages (taps, formulae, casks, one at a
            time), App Store apps (via mas, after you sign in), secrets, settings, then
            the Dock and wallpaper. It restarts the affected apps, scans again, and
            checks every item it wrote. If Homebrew is missing, packages wait: install
            it from brew.sh and run restore again.
            Saved secrets (Wi-Fi and share passwords, SSH keys, credential files) are
            decrypted only with --apply, after asking for the vault password (or
            reading it with --password-stdin, or using one this Mac remembers).
            """
    )

    @Option(name: .long, help: "The backup manifest to restore, or a snapshot id from `cairn snapshots`.")
    var from: String

    @Flag(name: .long, help: "Actually change this Mac (after showing the plan).")
    var apply = false

    @Option(name: .long, help: "With --apply: also write a verification report here.")
    var report: String?

    @Flag(name: .long, help: "Read the vault password from the first line of stdin instead of prompting.")
    var passwordStdin = false

    func run() throws {
        let source = try Snapshots.resolve(from)
        let backup = try ManifestCoder.read(from: source)
        // Secrets are saved beside the manifest (secrets.yaml); the vault sits at the
        // backup folder's root, a few levels up for a snapshot.
        let secrets = (try? SecretsFile.read(from: source.deletingLastPathComponent()
            .appendingPathComponent(VaultStore.secretsFileName))) ?? SecretsFile()
        let scanner = SetupScanner()
        let before = scanner.scan()
        let plan = RestorePlan.make(backup: backup, current: before.manifest, manual: MacRestorer.manualStep,
                                    savedSecrets: Set(secrets.secrets.keys),
                                    environment: MacRestorer.detectEnvironment())
        print(plan.render(), terminator: "")
        var restorer = MacRestorer()
        restorer.fontsFolder = FontStore.folder(near: source)
        for case .dock(let layout, _) in plan.changes {
            let missing = restorer.dockTiles(layout.apps).missing.filter { $0.hasPrefix("/") }
            if !missing.isEmpty {
                print("dock tiles waiting for their app (added once installed): "
                      + missing.map(RestorePlan.shortName).joined(separator: ", "))
            }
        }

        guard apply else {
            if !plan.changes.isEmpty { stderr("Dry run: nothing changed. Add --apply to make these changes.") }
            return
        }
        guard !plan.changes.isEmpty else { return }

        print("\nApplying…")
        let vaultFolder = Self.vaultFolder(near: source)
        let result = restorer.apply(plan, backup: source.standardized.path, secrets: secrets) {
            let envelope = try VaultStore.read(in: vaultFolder)
            // A key this Mac remembers (opt-in, `cairn vault remember`) skips the prompt.
            if let key = Vault.cachedKey(for: envelope, cache: KeychainVaultKeyCache()) { return key }
            return try Vault.unlock(envelope, password: readPassword("Vault password (to restore secrets): ", stdin: passwordStdin))
        } progress: { line in
            print("  \(line)")
        }
        if !result.restarted.isEmpty { print("Restarted: \(result.restarted.joined(separator: ", "))") }
        for w in result.warnings { stderr("note: \(w)") }
        var pending = try PendingDock.read()
        if pending.update(after: result) {
            try pending.write()
            try Dock.syncAgent(pending)
        }
        if !result.waitingForDock.isEmpty {
            print("Waiting to add to Dock: " + result.waitingForDock.map { RestorePlan.shortName($0.app) }.joined(separator: ", "))
            print("They're added within 5 minutes of being installed (or run `cairn dock --resume --apply`).")
        }

        // Let restarted apps settle before checking.
        Thread.sleep(forTimeInterval: 3)
        let after = scanner.scan().manifest
        let checks = RestoreVerification.check(result, after: after)
        let text = "\nVerification\n" + RestoreVerification.render(checks)
        print(text, terminator: "")
        let finish = Self.finishingSteps(result)
        print(finish, terminator: "")
        if let report { try (text + finish).write(toFile: report, atomically: true, encoding: .utf8) }
        if checks.contains(where: { $0.status == .mismatch || $0.status == .failed }) { throw ExitCode(1) }
    }
}

extension Restore {
    /// The nearest folder above the manifest holding vault.yaml, else the app's backup folder.
    static func vaultFolder(near manifest: URL) -> URL {
        VaultStore.folder(near: manifest, fallback: appBackupFolder())
    }

    /// What's left after a restore, printed last so it isn't lost in the scroll.
    static func finishingSteps(_ result: RestoreReport) -> String { result.finishingText }
}
#endif

#if os(macOS)
struct Dock: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Add Dock tiles a restore left out, once their apps are installed.",
        discussion: """
            With no options, lists the tiles waiting for their app.
            With --resume, prints which waiting apps are now installed and where they'd go.
            Nothing changes unless you also pass --apply. While tiles are waiting, a
            background agent runs `cairn dock --resume --apply` every 5 minutes.
            """
    )

    @Flag(name: .long, help: "Work out which waiting tiles can be added now.")
    var resume = false

    @Flag(name: .long, help: "With --resume: actually add them to the Dock.")
    var apply = false

    func validate() throws {
        if apply && !resume { throw ValidationError("--apply needs --resume.") }
    }

    func run() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var pending = try PendingDock.read()
        guard resume else {
            if pending.isEmpty { print("No Dock tiles are waiting.") }
            for e in pending.entries { print("\(RestorePlan.shortName(e.app))  (\(e.app), since \(e.added.formatted(date: .abbreviated, time: .omitted)))") }
            return
        }
        guard !pending.isEmpty else {
            print("No Dock tiles are waiting.")
            if apply { DockAgent().remove() }
            return
        }

        let dock = MacDock()
        let (raw, tiles) = try dock.current()
        let plan = pending.resume(current: tiles, isInstalled: dock.appExists, now: Date())
        for (index, app) in plan.inserts {
            let left = index > 0 ? RestorePlan.shortName(plan.dock[index - 1]) : "the start"
            print("+ \(RestorePlan.shortName(app)) after \(left)")
        }
        for (app, why) in plan.dropped { print("- \(RestorePlan.shortName(app)): \(why)") }
        // The agent runs every 5 minutes: keep its log quiet when nothing changed.
        if !plan.waiting.isEmpty && !(apply && plan.isEmpty) {
            print("still waiting: " + plan.waiting.map { RestorePlan.shortName($0.app) }.joined(separator: ", "))
        }
        guard apply else {
            if !plan.isEmpty { stderr("Dry run: nothing changed. Add --apply to update the Dock.") }
            return
        }
        guard !plan.isEmpty else { return }

        if !plan.inserts.isEmpty { try dock.write(raw: raw, inserts: plan.inserts) }
        pending.entries = plan.waiting
        try pending.write()
        print("[\(stamp)] Dock updated; \(plan.waiting.count) still waiting.")
        // The agent may be the one running this, so never reinstall it here: just
        // remove it once nothing is waiting. Last, because removing it stops this process.
        if pending.isEmpty { DockAgent().remove() }
    }

    /// After a restore: installs the agent while tiles are waiting, removes it once none are.
    static func syncAgent(_ pending: PendingDock) throws {
        let agent = DockAgent()
        if pending.isEmpty { agent.remove(); return }
        guard let cairn = Bundle.main.executableURL?.resolvingSymlinksInPath().path else { return }
        try agent.install(cairn: cairn)
    }
}
#endif

/// The app's settings (shared with the apps; see `AppFolder`).
var appDefaults: UserDefaults? { AppFolder.defaults }

/// The backup folder the app uses, so the CLI and the app agree.
func appBackupFolder() -> URL { AppFolder.backupFolder }

struct Health: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check that backups are reaching the backup folder. Changes nothing.",
        discussion: "Exits 1 if something needs attention. Add --scan to also explain what a scan leaves out."
    )

    @Flag(name: .long, help: "Scan this computer too, and explain anything left out.")
    var scan = false

    func run() throws {
        #if os(macOS)
        let agent = AutoBackupAgent().status
        let (automatic, tool) = (agent != nil, agent?.cairn)
        #else
        let (automatic, tool): (Bool, String?) = (SystemdAutoBackup().status != nil, nil)
        #endif
        let health = BackupHealth.check(BackupRun(folder: appBackupFolder()), device: SetupScanner().device().name,
                                        automatic: automatic, tool: tool)
        print("Backup folder: \(BackupFolder.displayPath(health.folder)) (\(health.available ? "available" : "not available"))")
        print("Last backup: \(health.lastBackup.map { HomeCardText.relative($0) } ?? "none yet")\(automatic ? ", automatic backups on" : "")")
        let notices = health.notices() + (scan ? ScanNotices.explain(SetupScanner().scan().warnings) : [])
        for n in notices { print("\n\(n.level == .warning ? "Needs attention" : "Note"): \(n.title)\n  \(n.detail)") }
        if notices.isEmpty { print("Everything looks good.") }
        if notices.contains(where: { $0.level == .warning }) { throw ExitCode(1) }
    }
}

struct Backup: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Scan this computer and save a snapshot, if anything changed since the last one.",
        discussion: """
            Read-only on this computer: it only writes the snapshot. Items you unchecked in the
            last snapshot stay unchecked. If the backup folder is offline (an unmounted NAS
            share), the snapshot is queued locally and copied over on a later run.
            """
    )

    @Option(name: .long, help: "The backup folder. Default: the one set in the app.")
    var to: String?

    @Flag(name: .long, help: "Save a snapshot even if nothing changed.")
    var force = false

    @Flag(name: .long, help: "Used by the auto-backup agent: log only when something happens.")
    var auto = false

    func run() throws {
        let folder = to.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? appBackupFolder()
        let result: BackupJob.Result
        do {
            result = try BackupJob.run(folder: folder, auto: auto, force: force)
        } catch {
            if auto { BackupJob.notifyFailure(error) }
            throw error
        }
        for line in result.lines { print(line) }
        for problem in result.problems { stderr(problem) }
        if auto { BackupJob.notify(result, folder: folder) }
    }
}

struct Snapshots: ParsableCommand {
    static func describe(_ p: SnapshotRetention.Policy) -> String {
        var parts: [String] = []
        if let k = p.keep { parts.append("at most \(k) snapshots") }
        if let b = p.maxBytes { parts.append("under \(ByteCountFormatter.string(fromByteCount: b, countStyle: .file))") }
        return parts.isEmpty ? "No limits: every snapshot is kept." : "Keeping " + parts.joined(separator: " and ") + " per computer (never fewer than \(SnapshotRetention.minimumKept))."
    }

    static let configuration = CommandConfiguration(
        abstract: "List snapshots, or show what changed between two.",
        discussion: """
            With no arguments, lists this computer's snapshots, newest first.
            With --diff, compares a snapshot with the one before it (default: the newest),
            or two snapshots with each other. To roll back, run
            `cairn restore --from <snapshot id>` (a dry run until you add --apply).

            With --clean-up, lists this computer's oldest snapshots that are over the
            limits (--keep, --max-mb, or the ones set in the app), and removes them
            with --apply. The newest 3 are always kept, and other computers'
            snapshots are never touched. --save-limits stores --keep and --max-mb as
            the app's setting, so every later backup cleans up on its own (0 turns a
            limit off).
            """
    )

    @Flag(name: .long, help: "Remove this computer's oldest snapshots that are over the limits (dry run unless --apply).")
    var cleanUp = false

    @Option(name: .long, help: "With --clean-up or --save-limits: keep at most this many snapshots.")
    var keep: Int?

    @Option(name: .long, help: "With --clean-up or --save-limits: keep this computer's snapshots under this many MB.")
    var maxMb: Int?

    @Flag(name: .long, help: "Save --keep and --max-mb as the limits every backup uses.")
    var saveLimits = false

    @Flag(name: .long, help: "With --clean-up: really remove them.")
    var apply = false

    @Option(name: .customLong("in"), help: "The backup folder. Default: the one set in the app.")
    var folder: String?

    @Flag(name: .long, help: "List every device's snapshots, not just this computer's.")
    var all = false

    @Flag(name: .long, help: "Show changes instead of listing.")
    var diff = false

    @Argument(help: "With --diff: one snapshot id (compared with its parent) or two.")
    var ids: [String] = []

    func validate() throws {
        if !diff && !ids.isEmpty { throw ValidationError("Snapshot ids only make sense with --diff.") }
        if ids.count > 2 { throw ValidationError("--diff takes at most two snapshot ids.") }
        if (keep.map { $0 < 0 } ?? false) || (maxMb.map { $0 < 0 } ?? false) { throw ValidationError("Limits can't be negative.") }
        if saveLimits && keep == nil && maxMb == nil { throw ValidationError("--save-limits needs --keep or --max-mb.") }
        if apply && !cleanUp { throw ValidationError("--apply only works with --clean-up.") }
    }

    func run() throws {
        let store = SnapshotStore(root: folder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? appBackupFolder())
        let device = all ? nil : SetupScanner().device().name
        if saveLimits {
            if let keep { AppFolder.set(keep, forKey: SnapshotRetention.Policy.keepKey) }
            if let maxMb { AppFolder.set(maxMb, forKey: SnapshotRetention.Policy.maxMBKey) }
            print("Saved. " + Self.describe(.saved))
            if !cleanUp { return }
        }
        if cleanUp {
            let saved = SnapshotRetention.Policy.saved
            let policy = SnapshotRetention.Policy(keep: keep ?? saved.keep, maxBytes: maxMb.map { Int64($0) * 1_000_000 } ?? saved.maxBytes)
            guard !policy.isOff else {
                print("No limits set. Pass --keep or --max-mb (add --save-limits to keep them).")
                return
            }
            let me = SetupScanner().device().name
            let report = try SnapshotRetention.prune(store, device: me, policy: policy, apply: apply)
            print(Self.describe(policy))
            if report.isEmpty { print("Nothing to remove."); return }
            for s in report.removed { print("\(apply ? "Removed" : "Would remove")  \(s.id)  \(s.info.summary)") }
            if !report.removedFonts.isEmpty {
                print("\(apply ? "Removed" : "Would remove") \(report.removedFonts.count) font cop\(report.removedFonts.count == 1 ? "y" : "ies") no snapshot uses.")
            }
            print("\(apply ? "Freed" : "Would free") \(ByteCountFormatter.string(fromByteCount: report.freedBytes, countStyle: .file)).")
            if !apply { print("Dry run: nothing removed. Add --apply to remove them.") }
            return
        }
        guard diff else {
            let list = store.list(device: device)
            if list.isEmpty { print("No snapshots in \(BackupFolder.displayPath(store.root))."); return }
            for s in list {
                let who = all ? "  \(s.info.device)" : ""
                print("\(s.id)  \(s.info.trigger.rawValue.padding(toLength: 6, withPad: " ", startingAt: 0))  \(s.info.summary)\(who)")
            }
            let queued = BackupRun(folder: store.root).queueStore.list(device: device)
            if !queued.isEmpty { print("\(queued.count) more queued locally until the backup folder is back.") }
            return
        }
        func find(_ id: String) throws -> Snapshot {
            guard let s = store.find(id, device: device) else { throw ValidationError("No snapshot \(id) (or it matches more than one).") }
            return s
        }
        let new = try ids.count == 2 ? find(ids[1]) : (ids.first.map(find) ?? store.list(device: device).first
            ?? { throw ValidationError("No snapshots yet.") }())
        let old = try ids.count == 2 ? find(ids[0]) : (store.parent(of: new)
            ?? { throw ValidationError("\(new.id) is the first snapshot; nothing to compare with.") }())
        print("\(old.id) → \(new.id)")
        print(ManifestDiff.between(try store.manifest(of: old), try store.manifest(of: new)).render(), terminator: "")
    }

    /// A manifest path, or a snapshot id in the app's backup folder.
    static func resolve(_ from: String) throws -> URL {
        // An empty id would match every snapshot by prefix and pick the newest.
        guard !from.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ValidationError("--from needs a backup file or a snapshot id (see `cairn snapshots --all`).")
        }
        let path = (from as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        if let s = SnapshotStore(root: appBackupFolder()).find(from) { return s.manifestURL }
        throw ValidationError("\(from) is neither a file nor a snapshot id (see `cairn snapshots --all`).")
    }
}

#if os(macOS)
struct AutoBackup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "auto-backup",
        abstract: "Turn automatic backups on or off, or show their status.",
        discussion: """
            `on` installs a user LaunchAgent that runs `cairn backup --auto` at login,
            every --every minutes, and shortly after Dock, Finder, keyboard or trackpad
            preferences change (at most once per 10 minutes). Log:
            ~/Library/Logs/Cairn/auto-backup.log
            """
    )

    enum Action: String, ExpressibleByArgument, CaseIterable { case on, off, status }

    @Argument(help: "on, off, or status.")
    var action: Action = .status

    @Option(name: .long, help: "With on: minutes between scheduled backups.")
    var every = AutoBackupAgent.defaultMinutes

    @Option(name: .long, help: "With on: the backup folder. Default: the one set in the app.")
    var to: String?

    func validate() throws {
        // launchd won't start the agent more than once per throttle interval anyway.
        let floor = AutoBackupAgent.throttleSeconds / 60
        if every < floor { throw ValidationError("--every must be at least \(floor) minutes.") }
    }

    func run() throws {
        let agent = AutoBackupAgent()
        switch action {
        case .status:
            guard let s = agent.status else { print("Auto-backup is off."); return }
            print("Auto-backup is on: every \(s.everyMinutes) minutes into \(BackupFolder.displayPath(URL(fileURLWithPath: s.folder))).")
            print("Log: \(BackupFolder.displayPath(agent.logURL))")
        case .off:
            agent.remove()
            print("Auto-backup is off.")
        case .on:
            guard let cairn = Bundle.main.executableURL?.resolvingSymlinksInPath().path else {
                throw ValidationError("Can't find this cairn binary.")
            }
            let folder = to.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? appBackupFolder()
            try agent.install(cairn: cairn, folder: folder, everyMinutes: every)
            print("Auto-backup is on: every \(every) minutes into \(BackupFolder.displayPath(folder)).")
        }
    }
}
#endif

#if os(macOS)
struct CLICommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cli",
        abstract: "Put the cairn command on your PATH, or take it off.",
        discussion: """
            `install` links cairn into ~/.local/bin (or /usr/local/bin) pointing at the cairn
            inside Cairn.app, so it follows the app's updates, and adds ~/.local/bin to
            your shell's PATH if needed. The app does this by itself when it opens from an
            Applications folder, unless turned off in Settings.
            """
    )

    enum Action: String, ExpressibleByArgument, CaseIterable { case install, remove, status }

    @Argument(help: "install, remove, or status.")
    var action: Action = .status

    func run() throws {
        let installer = CLIInstaller()
        switch action {
        case .status:
            switch installer.state() {
            case .notInstalled: print("The cairn command isn't on your PATH.")
            case .installed(let link, let target, let broken):
                print(broken ? "\(link.path) points at \(target), which is gone. Run `cairn cli install` from the app's copy."
                             : "\(link.path) → \(target)")
            case .taken(let link): print("\(link.path) is something else, so Cairn leaves it alone.")
            }
            print("Install by itself when the app opens: \(CLIInstaller.autoInstallEnabled ? "on" : "off")")
        case .install:
            guard let me = Bundle.main.executableURL?.resolvingSymlinksInPath(),
                  CLIInstaller.isCairnApp(me.path) else {
                throw ValidationError("Run this with the cairn inside Cairn.app, e.g. /Applications/Cairn.app/Contents/MacOS/cairn cli install.")
            }
            let done = try installer.install(target: me)
            AppFolder.set(true, forKey: CLIInstaller.autoInstallKey)
            print("Installed \(done.link.path) → \(me.path)")
            if let file = done.addedPathTo { print("Added ~/.local/bin to PATH in \(BackupFolder.displayPath(file)). Open a new Terminal window to use it.") }
        case .remove:
            try installer.remove()
            AppFolder.set(false, forKey: CLIInstaller.autoInstallKey)
            print("Removed the cairn command. The app won't add it again unless you turn it on in Settings.")
        }
    }
}
#endif

#if os(macOS)
struct NASCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "nas",
        abstract: "Connect the backup folder's NAS share before backups when it's reachable.",
        discussion: """
            With `on`, a backup whose folder is missing first checks whether the NAS
            answers on its file-sharing port (at home, or through a VPN such as
            WireGuard, Twingate or Teleport) and, if so, connects the share with the
            password saved in the Keychain, without a sign-in window. `connect` does
            that now. Cairn learns the share the first time it backs up while it's connected.
            """
    )

    enum Action: String, ExpressibleByArgument, CaseIterable { case on, off, status, connect }

    @Argument(help: "on, off, status, or connect.")
    var action: Action = .status

    /// Prints a problem on stderr and exits 1, without the usage text a ValidationError adds.
    private func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
        Foundation.exit(1)
    }

    func run() throws {
        let folder = appBackupFolder()
        let share = NASAutoMount.share(for: folder, remembered: NASAutoMount.remembered, syncFolder: SyncLocal().folder())
        switch action {
        case .on:
            NASAutoMount.isEnabled = true
            print("Cairn connects the NAS before backups when it's reachable.")
            if share == nil { print("It learns the share the next time it backs up while the share is connected.") }
        case .off:
            NASAutoMount.isEnabled = false
            print("Cairn no longer connects the NAS by itself.")
        case .status:
            print("Connect the NAS when reachable: \(NASAutoMount.isEnabled ? "on" : "off")")
            print("Backup folder: \(BackupFolder.displayPath(folder)) (\(FileManager.default.fileExists(atPath: folder.path) ? "available" : "not available"))")
            guard let share else { print("Share: not known yet"); return }
            print("Share: \(NASAutoMount.display(share))")
            if let (host, port) = NASAutoMount.endpoint(share) {
                print("Answering now: \(Reachability.answers(host: host, port: port) ? "yes" : "no")")
            }
        case .connect:
            switch NASAutoMount.connectIfNeeded(folder, enabled: true) {
            case .nothingToDo:
                print(FileManager.default.fileExists(atPath: folder.path)
                      ? "\(BackupFolder.displayPath(folder)) is already available."
                      : "Cairn doesn't know which share \(BackupFolder.displayPath(folder)) is on yet.")
            case .unreachable(let s): fail("\(s) isn't answering. Are you on its network or VPN?")
            case .connected(let s): print("Connected \(s).")
            case .failed(let s, let why): fail("Couldn't connect \(s): \(why)")
            case .folderMissing(let s, let missing, let found):
                fail(NASAutoMount.missingFolderMessage(share: s, folder: missing, lookAlikes: found))
            }
        }
    }
}
#endif

#if !os(macOS)
struct LinuxAutoBackup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "auto-backup",
        abstract: "Turn automatic backups on or off, or show their status.",
        discussion: """
            `on` adds systemd user units in ~/.config/systemd/user (no password) that
            run `cairn backup --auto` daily, a few minutes after login, and 10 minutes
            after a change to settings, installed packages, software sources or the
            config files Cairn backs up. A snapshot is saved only if something changed.
            Log: ~/.local/state/cairn/auto-backup.log
            """,
        aliases: ["autobackup"]
    )

    enum Action: String, ExpressibleByArgument, CaseIterable { case on, off, status }

    @Argument(help: "on, off, or status.")
    var action: Action = .status

    @Option(name: .long, help: "With on: the backup folder. Default: the one set in the app, whenever it runs.")
    var to: String?

    func run() throws {
        let units = SystemdAutoBackup()
        switch action {
        case .status:
            guard let s = units.status else { print("Auto-backup is off."); return }
            let folder = s.folder.map { BackupFolder.displayPath(URL(fileURLWithPath: $0)) } ?? "the app's backup folder"
            print("Auto-backup is on: daily, after login and after changes, into \(folder).")
            if let last = units.lastLogLine() { print("Last: \(last)") }
            print("Log: \(BackupFolder.displayPath(units.logURL))")
        case .off:
            try units.remove()
            print("Auto-backup is off.")
        case .on:
            guard let cairn = Bundle.main.executableURL?.resolvingSymlinksInPath().path else {
                throw ValidationError("Can't find this cairn binary.")
            }
            let folder = to.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true).path }
            try units.install(command: [cairn, "backup", "--auto"] + (folder.map { ["--to", $0] } ?? []))
            print("Auto-backup is on: daily, after login and after changes.")
        }
    }
}
#endif

struct Scan: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Scan this computer's setup into a manifest. Read-only: changes nothing."
    )

    @Option(name: .shortAndLong, help: "Write the manifest here instead of stdout.")
    var output: String?

    @Option(name: .long, help: "Only run these scanners, comma-separated: brew,mas,dock,displays,defaults. Default: all.")
    var only: String?

    @Option(name: .long, help: "Also scan this preferences domain (repeatable).")
    var domain: [String] = []

    @Flag(name: .shortAndLong, help: "Don't print warnings or the summary.")
    var quiet = false

    func validate() throws {
        _ = try sources()
    }

    func sources() throws -> Set<SetupScanner.Source> {
        guard let only else { return Set(SetupScanner.Source.here) }
        return Set(try only.split(separator: ",").map { name in
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard let s = SetupScanner.Source(rawValue: trimmed) else {
                throw ValidationError("Unknown scanner '\(trimmed)'. Choose from: "
                    + SetupScanner.Source.here.map(\.rawValue).joined(separator: ", ") + ".")
            }
            return s
        })
    }

    func run() throws {
        let report = SetupScanner(extraDomains: domain).scan(try sources())
        let yaml = try ManifestCoder.encode(report.manifest)

        if let output {
            try yaml.write(toFile: output, atomically: true, encoding: .utf8)
        } else {
            print(yaml, terminator: "")
        }

        guard !quiet else { return }
        for w in report.warnings { stderr("warning: \(w)") }
        let m = report.manifest
        var counts = ["\(m.packages.count) packages"]
        if !m.apps.isEmpty { counts.append("\(m.apps.count) App Store apps") }
        counts.append("\(m.settings.count) settings")
        if let dock = m.layout.dock { counts.append("\(dock.apps.count) Dock tiles") }
        if let displays = m.layout.displays { counts.append("\(displays.displays.count) displays") }
        if !m.dotfiles.isEmpty { counts.append("\(m.dotfiles.count) config files") }
        stderr("Scanned " + counts.joined(separator: ", ") + (output.map { " → \($0)" } ?? ""))
    }
}

struct Diff: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Compare two manifests. Exits 0 if they match, 1 if they differ."
    )

    @Argument(help: "The older manifest.")
    var old: String

    @Argument(help: "The newer manifest.")
    var new: String

    func run() throws {
        let a = try ManifestCoder.read(from: URL(fileURLWithPath: old))
        let b = try ManifestCoder.read(from: URL(fileURLWithPath: new))
        let diff = ManifestDiff.between(a, b)
        print(diff.render(), terminator: "")
        if !diff.isEmpty { throw ExitCode(1) }
    }
}

#if os(macOS)
struct Displays: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show the display arrangement, or restore a saved one.",
        discussion: """
            With no options, prints how the connected displays are arranged (read-only).
            With --from, prints what would change to match the manifest's saved layout.
            Nothing changes unless you also pass --apply.
            """
    )

    @Option(name: .long, help: "A manifest whose saved display layout to restore.")
    var from: String?

    @Flag(name: .long, help: "Actually rearrange the displays (after showing the plan).")
    var apply = false

    @Flag(name: .long, help: "With --apply: keep the change only until you log out.")
    var sessionOnly = false

    func validate() throws {
        if apply && from == nil { throw ValidationError("--apply needs --from <manifest>.") }
        if sessionOnly && !apply { throw ValidationError("--session-only only makes sense with --apply.") }
    }

    func run() throws {
        let system = DefaultDisplays()
        let found = try DisplayScanner(system: system).scan(using: ProcessRunner())
        for w in found.warnings { stderr("warning: \(w)") }
        let current = found.displays?.displays ?? []

        guard let from else {
            print(Self.render(current), terminator: "")
            return
        }
        let manifest = try ManifestCoder.read(from: URL(fileURLWithPath: from))
        guard let saved = manifest.layout.displays else {
            throw ValidationError("\(from) has no saved display layout.")
        }
        let plan = DisplayPlan.make(saved: saved, current: current)
        print(plan.render(), terminator: "")

        guard apply else {
            if !plan.isEmpty { stderr("Dry run: nothing changed. Add --apply to rearrange the displays.") }
            return
        }
        guard !plan.isEmpty else { return }
        for w in try system.apply(plan, permanently: !sessionOnly) { stderr("warning: \(w)") }
        print(sessionOnly ? "Done. The arrangement resets when you log out." : "Done.")
    }

    static func render(_ displays: [DisplayItem]) -> String {
        guard !displays.isEmpty else { return "No displays found.\n" }
        return displays.sorted { ($0.x, $0.y) < ($1.x, $1.y) }.map { d in
            var tags: [String] = []
            if d.main { tags.append("main") }
            if d.builtin { tags.append("built-in") }
            if d.rotation != 0 { tags.append("rotated \(d.rotation)°") }
            if let m = d.mirrorOf { tags.append("mirrors \(displays.first { $0.id == m }?.name ?? m)") }
            let suffix = tags.isEmpty ? "" : "  [\(tags.joined(separator: ", "))]"
            return "\(d.name)  at (\(d.x), \(d.y))  \(d.modeSummary)\(suffix)\n"
        }.joined()
    }
}
#endif

func stderr(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
}
