import ArgumentParser
import CairnCore
import Foundation
#if os(macOS)
import Network
#endif

struct SyncCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sync",
        abstract: "Keep this computer's setup in step with your other computers, through the backup folder.",
        discussion: """
            Computers sync either through a shared folder (the backup folder, such as a NAS
            share) or directly over the local network (`cairn sync mode direct`). Either
            way, each computer must be paired first: `cairn sync pair` finds computers
            on the network and both show a code to compare, or type each other's ID
            (`cairn sync id`, then `cairn sync pair <ID>` on the other computer).
            Each item is synced, kept on this computer only, or ignored: choose a preset
            (portable, everything, nothing), then change categories or single items.
            Apps and packages installed or removed here wait for you to say whether the
            other computers should be asked too (`cairn sync resolve <id> --share` or
            `--keep-here`). Changes from other computers are only applied with --apply,
            after the plan is shown, and an app removed elsewhere is only uninstalled
            here with `cairn sync resolve <id> --uninstall --apply`.
            """,
        subcommands: SyncCommand.subcommandList,
        defaultSubcommand: Status.self
    )

    #if os(macOS)
    static let subcommandList: [ParsableCommand.Type] = [Status.self, On.self, Off.self, Now.self, Scope.self, Resolve.self,
                                                         Devices.self, Folder.self, Mode.self, ID.self, Pair.self, Requests.self,
                                                         Accept.self, Ignore.self, Unpair.self]
    #else
    // Linux syncs through a shared folder; direct sync over the network is Mac-only for now.
    static let subcommandList: [ParsableCommand.Type] = [Status.self, On.self, Off.self, Now.self, Scope.self, Resolve.self,
                                                         Devices.self, Folder.self, ID.self, Pair.self, Requests.self,
                                                         Accept.self, Ignore.self, Unpair.self]
    #endif

    struct Options: ParsableArguments {
        @Option(name: .long, help: "The backup folder. Default: the one set in the app.")
        var folder: String?

        var backupFolder: URL {
            folder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? appBackupFolder()
        }
        var local: SyncLocal { SyncLocal() }
        var mode: SyncMode { local.mode() }
        /// Where sync's files live: the backup folder, or this computer (direct mode).
        var url: URL { local.syncRoot(mode: mode, backupFolder: backupFolder) }
        /// Sync's files, finding this computer's own folder by its device ID.
        var store: SyncStore { SyncStore(root: url, me: try? local.identity().deviceID) }
    }

    /// Scans this computer and plans a sync (writes nothing).
    static func prepare(_ options: Options) throws -> (run: SyncRun, scan: Manifest, secrets: SecretsFile, plan: SyncPlan) {
        let scan = SetupScanner().scan().manifest
        let local = options.local
        let run = SyncRun(store: options.store, device: scan.device,
                          identity: try local.identity(), trusted: local.trust().ids)
        // Secrets are always captured into the backup folder's vault files.
        let secrets = VaultStore.readSecrets(in: options.backupFolder, device: scan.device.name)
        return (run, scan, secrets, run.plan(local: scan, secrets: secrets))
    }

    #if os(macOS)
    /// Other computers running Cairn on the network, found within `seconds`.
    static func discover(seconds: Double, device: String) async -> [(SyncPeer, NWEndpoint, NWInterface?)] {
        let found = FoundPeers()
        let bonjour = SyncBonjour { peers in found.set(peers) }
        bonjour.start(device: device, osVersion: "", groupTag: nil, deviceID: nil, announce: false)
        try? await Task.sleep(for: .seconds(seconds))
        let peers = found.get()
        defer { bonjour.stop() }
        return peers.compactMap { p in bonjour.endpoint(for: p).map { (p, $0, bonjour.cable(for: p)) } }
    }

    static func context(_ options: Options, device: Device) throws -> DirectSyncContext {
        let local = options.local
        return DirectSyncContext(identity: try local.identity(), name: device.name, local: local,
                                 store: options.store, exchange: options.mode == .direct)
    }
    #endif

    /// `macos` → macOS, for listing computers.
    static func osName(_ os: String) -> String {
        ["macos": "macOS", "linux": "Linux", "windows": "Windows"][os] ?? os
    }

    static func requireOn(_ store: SyncStore, _ device: String) throws {
        guard store.config(device: device).enabled else {
            throw ValidationError("Sync is off on this computer. Turn it on with `cairn sync on`.")
        }
    }

    static func render(_ plan: SyncPlan) -> String {
        var out = ""
        if !plan.outgoing.isEmpty {
            out += "Changes from this computer (\(plan.outgoing.count)):\n"
            for (id, e) in plan.outgoing.sorted(by: { $0.key < $1.key }) {
                out += "  \(e.removed ? "-" : "↑") \(SyncItems.describe(id, e.value).title)  [\(id)]\n"
            }
        }
        if !plan.incoming.isEmpty {
            out += "From your other computers (\(plan.incoming.count)):\n"
            for i in plan.incoming {
                out += "  ↓ \(i.title) from \(i.entry.device)\(i.current == nil ? " (new here)" : "")  [\(i.id)]\n"
            }
        }
        if !plan.conflicts.isEmpty {
            out += "Changed here and elsewhere (\(plan.conflicts.count)); this computer's value was kept:\n"
            for c in plan.conflicts { out += "  ! \(c.title): \(c.theirs.device) changed it too  [\(c.id)]\n" }
            out += "  Use `cairn sync resolve <id> --theirs` or `--mine`.\n"
        }
        if !plan.asks.isEmpty {
            out += "Installed or removed here, not yet shared (\(plan.asks.count)):\n"
            for a in plan.asks { out += "  ? \(a.title) \(a.isRemoval ? "removed" : "installed")  [\(a.id)]\n" }
            out += "  Ask your other computers to do the same with `cairn sync resolve <id> --share`, or `--keep-here`.\n"
        }
        if !plan.removedElsewhere.isEmpty {
            out += "Removed on another computer (left as is here until you say):\n"
            for r in plan.removedElsewhere { out += "  · \(r.title) on \(r.entry.device)  [\(r.id)]\n" }
            out += "  `cairn sync resolve <id> --uninstall` shows what removing one here would do; `--skip` keeps it.\n"
        }
        return out.isEmpty ? "In sync.\n" : out
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show what a sync would do. Changes nothing.")
        @OptionGroup var options: Options

        func run() throws {
            let p = try SyncCommand.prepare(options)
            let config = p.run.store.config(device: p.scan.device.name)
            print("Sync is \(config.enabled ? "on" : "off") on \(p.scan.device.name) (preset: \(config.preset.title)).")
            print("This computer's ID: \(try options.local.identity().deviceID)")
            print(options.mode == .folder ? "Through the folder \(BackupFolder.displayPath(options.backupFolder))"
                                          : "Directly between computers on the local network")
            let trust = options.local.trust()
            print("Paired with: " + (trust.devices.isEmpty ? "no computers yet (see `cairn sync pair`)" : trust.devices.map(\.name).joined(separator: ", ")))
            // A Linux computer has no App Store or Mac app preferences to sync.
            for c in ChecklistCategory.allCases where isMacHost || ![.appStore, .appPreferences].contains(c) {
                let choice = config.categoryScope(c).map(\.title) ?? "preset"
                print("  \(c.title): \(choice)")
            }
            if !config.items.isEmpty { print("  \(config.items.count) single-item choice(s)") }
            guard config.enabled else { return }
            print("")
            print(SyncCommand.render(p.plan), terminator: "")
        }
    }

    struct On: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Turn sync on for this computer (publishes nothing until `cairn sync now`).")
        @OptionGroup var options: Options
        @Option(name: .long, help: "Start from a preset: portable (default), everything, or nothing.")
        var preset: SyncPreset?

        func run() throws {
            let store = options.store
            let device = SetupScanner().scan().manifest.device.name
            var config = store.config(device: device)
            config.enabled = true
            if let preset { config.apply(preset) }
            _ = try store.ensureGroup(now: Date())
            try store.saveConfig(config, device: device)
            print("Sync is on for \(device), preset \(config.preset.title): \(config.preset.summary)")
            print("Run `cairn sync now` to publish this computer's setup and see changes from your other computers.")
        }
    }

    struct Off: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Turn sync off for this computer (its choices are kept).")
        @OptionGroup var options: Options

        func run() throws {
            let store = options.store
            let device = SetupScanner().scan().manifest.device.name
            var config = store.config(device: device)
            config.enabled = false
            try store.saveConfig(config, device: device)
            print("Sync is off for \(device).")
        }
    }

    struct Now: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Publish this computer's changes, and show (or with --apply, apply) changes from other computers.",
            discussion: """
                Publishing only writes this computer's sync files. In direct mode it then trades
                changes with paired computers found on the network. Incoming changes go through
                restore: shown first, applied only with --apply, in dependency order, then
                checked. Ones that didn't land are offered again.
                """
        )
        @OptionGroup var options: Options
        @Flag(name: .long, help: "Apply incoming changes to this computer.")
        var apply = false
        @Option(name: .long, parsing: .upToNextOption, help: "With --apply: only these item ids.")
        var only: [String] = []
        @Flag(name: .long, help: "Read the vault password from the first line of stdin instead of prompting.")
        var passwordStdin = false

        func run() async throws {
            var p = try SyncCommand.prepare(options)
            try SyncCommand.requireOn(p.run.store, p.scan.device.name)
            try p.run.publish(p.plan)
            if !p.plan.outgoing.isEmpty { print("Published \(p.plan.outgoing.count) change(s) from this computer.") }

            #if os(macOS)
            if options.mode == .direct {
                let trust = options.local.trust()
                let context = try SyncCommand.context(options, device: p.scan.device)
                let online = await SyncCommand.discover(seconds: 3, device: p.scan.device.name)
                    .filter { peer, _, _ in peer.deviceID.map(trust.isTrusted) ?? false }
                if online.isEmpty { print("No paired computers found on the network right now.") }
                for (peer, endpoint, cable) in online {
                    do {
                        let n = try await DirectSyncClient.sync(endpoint, via: cable, context: context)
                        print("Synced with \(peer.device)\(n > 0 ? " (\(n) computer\(n == 1 ? "" : "s") updated)" : "").")
                    } catch {
                        stderr("\(peer.device): \(error.localizedDescription)")
                    }
                }
                // Plan again with what came in.
                p.plan = p.run.plan(local: p.scan, secrets: p.secrets)
            }
            #endif
            print(SyncCommand.render(p.plan), terminator: "")

            let incoming = p.plan.incoming.filter { only.isEmpty || only.contains($0.id) }
            let unknown = only.filter { id in !p.plan.incoming.contains { $0.id == id } }
            if !unknown.isEmpty { stderr("Not waiting to come in: \(unknown.joined(separator: ", ")) (see the ids above).") }
            guard !incoming.isEmpty else { return }
            try SyncCommand.applyIncoming(incoming, run: p.run, before: p.scan, backupFolder: options.backupFolder,
                                          apply: apply, passwordStdin: passwordStdin)
        }
    }

    #if !os(macOS)
    /// Linux: incoming changes go through the Linux restore (setup kit); ones Linux
    /// can't apply are listed with why. Shown first; applied only with `apply`.
    static func applyIncoming(_ incoming: [SyncIncoming], run: SyncRun, before: Manifest, backupFolder folder: URL,
                              apply: Bool, passwordStdin: Bool) throws {
        let os = Dictionary(run.store.devices().map { ($0.info.name, $0.info.os) }, uniquingKeysWith: { a, _ in a })
        let split = SyncApplicability.forLinux(incoming, device: before.device, os: { os[$0] })
        for s in split.skipped { print("  skipped \(s.item.title): \(s.reason)") }
        guard !split.apply.isEmpty else { return }
        let (manifest, secrets) = SyncApplicability.restore(for: split.apply, device: before.device, os: { os[$0] }, now: Date())
        var key: VaultKey?
        if !secrets.secrets.isEmpty, let envelope = try? VaultStore.read(in: folder) {
            key = Vault.cachedKey(for: envelope, cache: PlatformVaultKeyCache.make())
            if key == nil, apply {
                key = try? Vault.unlock(envelope, password: readPassword("Vault password (to restore secrets, Enter to skip): ", stdin: passwordStdin))
            }
        }
        print("\nTo bring in:")
        let result = try LinuxRestoreRun(manifest: manifest, secrets: secrets, vaultKey: key).run(apply: apply) { print($0) }
        guard apply else { return }
        let after = SetupScanner().scan().manifest
        try run.taken(split.apply, after: after, secrets: VaultStore.readSecrets(in: folder, device: before.device.name))
        if result.status != 0 { throw ExitCode(result.status) }
    }
    #else
    /// Restores incoming changes: plan, then (with `apply`) write, check, and record what landed.
    static func applyIncoming(_ incoming: [SyncIncoming], run: SyncRun, before: Manifest, backupFolder folder: URL,
                              apply: Bool, passwordStdin: Bool) throws {
        let (manifest, secrets) = SyncEngine.manifest(for: incoming, device: before.device, now: Date())
        let plan = RestorePlan.make(backup: manifest, current: before, manual: MacRestorer.manualStep,
                                    savedSecrets: Set(secrets.secrets.keys), environment: MacRestorer.detectEnvironment())
        // Ones this computer already has (changed here by hand, or by an earlier restore).
        let here = Dictionary(SyncItems.from(before).map { ($0.id, $0.value.hash) }, uniquingKeysWith: { a, _ in a })
        let same = incoming.filter { $0.entry.hash != nil && here[$0.id] == $0.entry.hash }
        print("\nTo bring in:")
        if plan.changes.isEmpty { print("  nothing to change on this computer") } else { print(plan.render(), terminator: "") }
        if !same.isEmpty { print("Already the same here: " + same.map(\.title).joined(separator: ", ")) }
        guard apply else {
            if !plan.changes.isEmpty { stderr("Dry run: nothing changed on this computer. Add --apply to bring these in.") }
            return
        }
        guard !plan.changes.isEmpty else {
            try run.taken(incoming, after: before, secrets: VaultStore.readSecrets(in: folder, device: before.device.name))
            if !same.isEmpty { print("Recorded as synced.") }
            return
        }
        print("\nApplying…")
        let result = MacRestorer().apply(plan, backup: "sync", secrets: secrets, unlock: {
            let envelope = try VaultStore.read(in: folder)
            if let key = Vault.cachedKey(for: envelope, cache: KeychainVaultKeyCache()) { return key }
            return try Vault.unlock(envelope, password: readPassword("Vault password (to restore secrets): ", stdin: passwordStdin))
        }, progress: { print("  \($0)") })
        if !result.restarted.isEmpty { print("Restarted: \(result.restarted.joined(separator: ", "))") }
        var pending = try PendingDock.read()
        if pending.update(after: result) {
            try pending.write()
            try Dock.syncAgent(pending)
        }
        Thread.sleep(forTimeInterval: 3)
        let after = SetupScanner().scan().manifest
        let checks = RestoreVerification.check(result, after: after)
        print("\nVerification\n" + RestoreVerification.render(checks), terminator: "")
        print(result.finishingText, terminator: "")
        try run.taken(incoming, after: after, secrets: VaultStore.readSecrets(in: folder, device: before.device.name))
        if checks.contains(where: { $0.status == .mismatch || $0.status == .failed }) { throw ExitCode(1) }
    }
    #endif

    struct Scope: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Choose what syncs: a preset, a category, or one item.",
            discussion: """
                Examples:
                  cairn sync scope --preset portable
                  cairn sync scope lookAndLayout synced
                  cairn sync scope layout:dock this-mac
                  cairn sync scope package:cask:vlc default
                Categories: \(ChecklistCategory.allCases.map(\.rawValue).joined(separator: ", ")).
                Item ids are shown by `cairn sync status` and `cairn sync now`.
                """
        )
        @OptionGroup var options: Options
        @Option(name: .long, help: "Start over from a preset: portable, everything, or nothing.")
        var preset: SyncPreset?
        @Argument(help: "A category or an item id.")
        var target: String?
        @Argument(help: "synced, this-mac, ignored, or default.")
        var scope: String?

        func run() throws {
            let store = options.store
            let device = SetupScanner().scan().manifest.device.name
            var config = store.config(device: device)
            if let preset { config.apply(preset) }
            if let target {
                guard let scope else { throw ValidationError("Say synced, this-mac, ignored, or default.") }
                let value: SyncScope?
                switch scope {
                case "synced": value = .synced
                case "this-mac", "thisMac": value = .thisMac
                case "ignored": value = .ignored
                case "default": value = nil
                default: throw ValidationError("Unknown choice \"\(scope)\": use synced, this-mac, ignored, or default.")
                }
                if let category = ChecklistCategory(rawValue: target) {
                    config.setCategory(category, value)
                } else {
                    config.items[target] = value
                }
            }
            try store.saveConfig(config, device: device)
            print("Saved. Preset: \(config.preset.title); \(config.categories.count) category and \(config.items.count) item choice(s).")
        }
    }

    struct Resolve: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Settle a conflict, or skip an incoming change.",
            discussion: """
                --mine keeps this computer's value (already published). --theirs brings in the
                other computer's value (with --apply). --skip stops offering an incoming change
                until that item changes again elsewhere, or stops listing an item another
                computer removed. --uninstall removes an app or package another computer removed
                (shown first; with --apply it runs). --share asks the other computers to install
                or remove what was installed or removed here; --keep-here keeps it to
                this computer.
                """
        )
        @OptionGroup var options: Options
        @Argument(help: "The item id.")
        var id: String
        @Flag(name: .long) var mine = false
        @Flag(name: .long) var theirs = false
        @Flag(name: .long) var skip = false
        @Flag(name: .long) var uninstall = false
        @Flag(name: .long) var share = false
        @Flag(name: .long) var keepHere = false
        @Flag(name: .long, help: "With --theirs or --uninstall: actually change this computer.")
        var apply = false
        @Flag(name: .long, help: "Read the vault password from stdin.")
        var passwordStdin = false

        func run() throws {
            guard [mine, theirs, skip, uninstall, share, keepHere].filter({ $0 }).count == 1 else {
                throw ValidationError("Pick one of --mine, --theirs, --skip, --uninstall, --share, or --keep-here.")
            }
            let p = try SyncCommand.prepare(options)
            let store = p.run.store, device = p.scan.device.name
            if share || keepHere {
                guard let ask = p.plan.asks.first(where: { $0.id == id }) else { throw ValidationError("Nothing installed or removed here is waiting for \(id).") }
                if share {
                    let (base, out) = SyncEngine.share(ask, base: store.base(device: device), device: device, now: Date())
                    try store.publish(out, device: device)
                    try store.saveBase(base, device: device)
                    print("Shared: your other computers will be asked to \(ask.isRemoval ? "remove" : "install") \(ask.title).")
                } else {
                    try store.saveBase(SyncEngine.keepHere(ask, base: store.base(device: device)), device: device)
                    print("Kept to this computer: \(ask.title).")
                }
                return
            }
            if uninstall {
                guard let r = p.plan.removedElsewhere.first(where: { $0.id == id }), let value = r.current else {
                    throw ValidationError("\(id) wasn't removed on another computer (see `cairn sync now`).")
                }
                #if os(macOS)
                let remover = SoftwareRemover()
                guard let removal = remover.removal(for: value) else {
                    throw ValidationError("Cairn can only remove Homebrew formulae and casks and App Store apps; remove \(r.title) yourself.")
                }
                print("To remove \(r.title) (removed on \(r.entry.device)): \(removal.summary)")
                guard apply else { stderr("Dry run: nothing changed on this computer. Add --apply to remove it."); return }
                try remover.remove(removal)
                try store.saveBase(SyncEngine.dismissRemoval(id, base: store.base(device: device)), device: device)
                print("Removed \(r.title).")
                #else
                _ = value
                throw ValidationError("Sync doesn't uninstall on Linux yet. Remove \(r.title) yourself, then `cairn sync resolve \(id) --skip`.")
                #endif
                return
            }
            if skip, p.plan.removedElsewhere.contains(where: { $0.id == id }) {
                try store.saveBase(SyncEngine.dismissRemoval(id, base: store.base(device: device)), device: device)
                print("Stopped listing \(id) as removed elsewhere.")
                return
            }
            if skip {
                guard let item = p.plan.incoming.first(where: { $0.id == id }) else { throw ValidationError("No incoming change for \(id).") }
                try store.saveBase(SyncEngine.skip(item, base: store.base(device: device)), device: device)
                print("Skipped \(item.title). It's offered again if it changes on another computer.")
                return
            }
            guard let conflict = p.plan.conflicts.first(where: { $0.id == id }) else { throw ValidationError("No conflict for \(id).") }
            if mine {
                try store.saveBase(SyncEngine.keepMine(id, base: store.base(device: device)), device: device)
                print("Kept this computer's \(conflict.title).")
            } else {
                try SyncCommand.applyIncoming([SyncEngine.incoming(from: conflict)], run: p.run, before: p.scan,
                                              backupFolder: options.backupFolder, apply: apply, passwordStdin: passwordStdin)
            }
        }
    }

    struct Devices: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the computers syncing through this folder, and their backups.")
        @OptionGroup var options: Options

        func run() throws {
            let store = options.store
            let snapshots = SnapshotStore(root: options.backupFolder)
            let trust = options.local.trust()
            let syncing = store.devices()
            var names = syncing.map(\.info.name)
            for s in snapshots.list() where !names.contains(s.info.device) { names.append(s.info.device) }
            for d in trust.devices where !names.contains(d.name) { names.append(d.name) }
            guard !names.isEmpty else { print("No computers yet."); return }
            for name in names {
                let sync = syncing.first { $0.info.name == name }
                let latest = snapshots.latest(device: name)
                var line = "\(name)"
                if let id = sync?.info.deviceID ?? trust.devices.first(where: { $0.name == name })?.id {
                    line += "  [\(id.short)…]" + (trust.isTrusted(id) ? " paired" : "")
                }
                if let i = sync?.info { line += "  \(SyncCommand.osName(i.os)) \(i.osVersion)" }
                line += sync.map { $0.config.enabled ? "  sync on" : "  sync off" } ?? "  not syncing"
                if let last = sync?.info.lastSync { line += ", synced \(HomeCardText.relative(last))" }
                if let latest { line += "  · latest backup \(latest.id)" }
                print(line)
            }
        }
    }

    #if os(macOS)
    struct Mode: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Sync through a shared folder (NAS) or directly between computers.")
        @OptionGroup var options: Options
        @Argument(help: "folder or direct. Leave out to show the current mode.")
        var mode: SyncMode?

        func run() throws {
            guard let mode else { print(options.mode.title + ". " + options.mode.summary); return }
            let before = options.url
            try options.local.saveMode(mode)
            // Keep this computer's choices when switching where sync's files live.
            let device = SetupScanner().scan().manifest.device.name
            let config = SyncStore(root: before, me: try? options.local.identity().deviceID).config(device: device)
            let after = options.local.syncRoot(mode: mode, backupFolder: options.backupFolder)
            try SyncStore(root: after, me: try? options.local.identity().deviceID).saveConfig(config, device: device)
            print("\(mode.title). \(mode.summary)")
        }
    }
    #endif

    struct Folder: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Choose the folder computers sync through (folder mode): a NAS share or any folder.",
            discussion: """
                Every computer should use the same folder. Examples:
                  cairn sync folder                                  # show it
                  cairn sync folder /Volumes/Backups/Cairn           # a folder (a mounted share is remembered)
                  cairn sync folder --connect smb://nas.local/Backups Cairn
                                                                     # connect the share, use its Cairn folder
                  cairn sync folder --default                        # back to the backup folder
                Connecting asks macOS, which shows its own sign-in window if the NAS needs one.
                """
        )
        @OptionGroup var options: Options
        @Argument(help: "The folder. With --connect: a folder inside the share (default: its top).")
        var path: String?
        @Option(name: .long, help: "A share to connect first, e.g. smb://nas.local/Backups.")
        var connect: String?
        @Flag(name: .long, help: "Use the backup folder again.")
        var `default` = false

        func run() async throws {
            let local = options.local
            if path == nil, connect == nil, !`default` {
                let f = local.folder()
                print(BackupFolder.displayPath(f?.url ?? options.backupFolder) + (f == nil ? " (the backup folder)" : ""))
                if let share = f?.share { print("On \(share)") }
                if options.mode != .folder { print("Not used now: this computer syncs directly (`cairn sync mode folder` to change).") }
                return
            }
            var chosen: SyncFolder?
            if !`default` {
                var url: URL
                if let connect {
                    #if os(macOS)
                    guard SyncFolder.withoutPassword(connect) != nil else { throw ValidationError("\(connect) isn't a share address, e.g. smb://nas.local/Backups.") }
                    let mount = try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, Error>) in
                        NetworkShareMounter.mount(connect) { c.resume(with: $0) }
                    }
                    url = path.map { mount.appendingPathComponent($0, isDirectory: true) } ?? mount
                    #else
                    throw ValidationError("On Linux, open \(connect) in Files first, then give its folder (under /run/user/\(getuid())/gvfs).")
                    #endif
                } else {
                    url = URL(fileURLWithPath: (path! as NSString).expandingTildeInPath, isDirectory: true)
                }
                url = url.standardizedFileURL
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                    throw ValidationError("\(url.path) isn't a folder (create it first).")
                }
                if url != options.backupFolder.standardizedFileURL {
                    #if os(macOS)
                    chosen = SyncFolder(path: url.path, share: NetworkShareMounter.share(containing: url)?.address)
                    #else
                    chosen = SyncFolder(path: url.path, share: SyncFolder.gvfsShare(url.path))
                    #endif
                }
            }
            // Keep this computer's choices in the new folder.
            let device = SetupScanner().device().name
            let config = options.store.config(device: device)
            try local.saveFolder(chosen)
            let store = options.store
            if config.enabled, options.mode == .folder {
                try store.saveConfig(config, device: device)
                _ = try store.ensureGroup(now: Date())
            }
            let note = chosen == nil ? " (the backup folder)" : chosen?.share.map { " (on \($0))" } ?? ""
            print("Computers sync through \(BackupFolder.displayPath(chosen?.url ?? options.backupFolder))\(note).")
            if options.mode != .folder { print("It's used in folder mode: `cairn sync mode folder`.") }
        }
    }

    struct ID: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "id", abstract: "Show this computer's device ID, to pair from another computer.")
        @OptionGroup var options: Options
        func run() throws { print(try options.local.identity().deviceID) }
    }

    struct Pair: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Pair with another computer: find it on the network, or type its ID.",
            discussion: """
                With no arguments, lists computers running Cairn on the network.
                --to <name> asks that computer to pair: both show the same code, and its user
                accepts (Cairn must be open there). If the request doesn't arrive, pair
                by ID instead: run `cairn sync id` on each computer and `cairn sync pair <ID>`
                on the other (both sides must add each other).
                """
        )
        @OptionGroup var options: Options
        @Argument(help: "The other computer's device ID, to pair by hand.")
        var deviceID: String?
        @Option(name: .long, help: "A name for a computer paired by ID.")
        var name: String?
        @Option(name: .long, help: "Pair with this computer found on the network.")
        var to: String?

        func run() async throws {
            let local = options.local
            if let deviceID {
                guard let id = DeviceID(parsing: deviceID) else { throw ValidationError("That isn't a device ID (like ABCDE-FGHIJ-KLMNO-PQRST).") }
                guard id != (try local.identity().deviceID) else { throw ValidationError("That's this computer's own ID.") }
                var trust = local.trust()
                trust.trust(id, name: name ?? trust.device(id)?.name ?? "", publicKey: nil, how: .manual, now: Date())
                try local.saveTrust(trust)
                print("Paired with \(id) on this side. Add this computer's ID on the other one too: \(try local.identity().deviceID)")
                return
            }
            #if os(macOS)
            let scan = SetupScanner().scan().manifest
            print("Looking for computers running Cairn…")
            let found = await SyncCommand.discover(seconds: 4, device: scan.device.name)
            guard let to else {
                if found.isEmpty { print("None found. Is Cairn open with sync on, on the other computer? Or pair by ID.") }
                for (p, _, cable) in found {
                    let paired = p.deviceID.map(local.trust().isTrusted) ?? false
                    print("  \(p.device)  macOS \(p.osVersion)\(p.deviceID.map { "  [\($0.short)…]" } ?? "")\(paired ? "  paired" : p.accepts ? "" : "  (not accepting)")\(cable != nil ? "  (Thunderbolt cable)" : "")")
                }
                if !found.isEmpty { print("Pair with `cairn sync pair --to <name>`.") }
                return
            }
            guard let (peer, endpoint, cable) = found.first(where: { $0.0.device.localizedCaseInsensitiveCompare(to) == .orderedSame }) else {
                throw ValidationError("No computer called \(to) found on the network.")
            }
            let context = try SyncCommand.context(options, device: scan.device)
            let device = try await DirectSyncClient.pair(endpoint, via: cable, expected: peer.deviceID, context: context) { code in
                print("Code: \(code)")
                print("Check that \(peer.device) shows the same code, and accept there. Waiting…")
            }
            print("Paired with \(device.name) (\(device.id)).")
            #else
            _ = to
            throw ValidationError("On Linux, pair by ID: run `cairn sync id` on each computer and `cairn sync pair <ID>` on the other.")
            #endif
        }
    }

    struct Requests: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List computers in the shared folder asking to sync.")
        @OptionGroup var options: Options
        func run() throws {
            let local = options.local
            let requests = options.store.requests(trust: local.trust(), me: try local.identity().deviceID)
            if requests.isEmpty { print("No requests."); return }
            for r in requests { print("  \(r.name)  \(SyncCommand.osName(r.os)) \(r.osVersion)  ID \(r.deviceID!)") }
            print("Check the ID on that computer (`cairn sync id`), then `cairn sync accept <ID>` or `cairn sync ignore <ID>`.")
        }
    }

    struct Accept: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Accept a computer asking to sync through the shared folder.")
        @OptionGroup var options: Options
        @Argument var deviceID: String
        func run() throws {
            guard let id = DeviceID(parsing: deviceID) else { throw ValidationError("That isn't a device ID.") }
            let local = options.local
            guard let info = options.store.requests(trust: local.trust(), me: try local.identity().deviceID)
                .first(where: { $0.deviceID == id }) else { throw ValidationError("No request from \(id).") }
            var trust = local.trust()
            trust.trust(id, name: info.name, publicKey: info.publicKey, how: .folder, now: Date())
            try local.saveTrust(trust)
            if options.store.config(device: SetupScanner().device().name).enabled {
                print("Now syncing with \(info.name).")
            } else {
                print("Accepted \(info.name). Sync is off on this computer: turn it on with `cairn sync on` to start syncing.")
            }
        }
    }

    struct Ignore: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Turn down a computer's request to sync.")
        @OptionGroup var options: Options
        @Argument var deviceID: String
        func run() throws {
            guard let id = DeviceID(parsing: deviceID) else { throw ValidationError("That isn't a device ID.") }
            var trust = options.local.trust()
            trust.ignore(id)
            try options.local.saveTrust(trust)
            print("Ignored \(id).")
        }
    }

    struct Unpair: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Stop syncing with a paired computer.")
        @OptionGroup var options: Options
        @Argument var deviceID: String
        func run() throws {
            guard let id = DeviceID(parsing: deviceID) else { throw ValidationError("That isn't a device ID.") }
            var trust = options.local.trust()
            guard let d = trust.device(id) else { throw ValidationError("Not paired with \(id).") }
            trust.remove(id)
            try options.local.saveTrust(trust)
            print("Unpaired \(d.name.isEmpty ? id.description : d.name).")
        }
    }
}

#if os(macOS)
/// Peers found by a short Bonjour browse (set from the main queue).
final class FoundPeers: @unchecked Sendable {
    private var peers: [SyncPeer] = []
    private let lock = NSLock()
    func set(_ p: [SyncPeer]) { lock.lock(); peers = p; lock.unlock() }
    func get() -> [SyncPeer] { lock.lock(); defer { lock.unlock() }; return peers }
}
#endif

extension SyncPreset: ExpressibleByArgument {}
extension SyncMode: ExpressibleByArgument {}
