import Adwaita
import CAdw
import CairnCore
import Foundation

// Cairn for GNOME: a thin window over CairnCore, like the Mac app over SwiftUI.
// Read-only on this computer: scanning only reads, and backing up only writes a
// snapshot into the backup folder. Restore stays in the `cairn` CLI for now.
//
// Note: in a container over GTK Broadway, Cairn's buttons stopped responding
// after the first click that changed state. On a real GNOME Wayland desktop
// (Ubuntu 26.04) clicks keep working, so that was a Broadway quirk. Test the
// app on a real desktop, not over Broadway.

@main
struct CairnGnome: App {
    var app: AdwaitaApp

    init() {
        // sudo runs `cairn-gnome --askpass` to ask for the password during a restore.
        if CommandLine.arguments.contains("--askpass") { exit(Askpass.run()) }
        // The auto-backup timer runs `cairn-gnome --backup` (the AppImage has no separate cairn).
        if CommandLine.arguments.contains("--backup") { exit(AutoBackupRun.run()) }
        // Opened as an AppImage: put Cairn in the app grid so it needn't be found in a terminal.
        AppImageIntegration.integrateIfNeeded()
        app = AdwaitaApp(id: "dev.cairn.Cairn")
    }

    var scene: Scene {
        Window(id: "main") { window in
            MainView(app: app, window: window)
        }
        .defaultSize(width: 1000, height: 720)
        .title("Cairn")
        .closeShortcut()
        .quitShortcut()
    }
}

/// A page in the sidebar.
enum Destination: Hashable, Identifiable {
    case home
    /// Sync, under Home like the Mac app's sidebar.
    case sync
    /// The "Setup" heading above the categories: shown, never selected.
    case setupHeading
    case category(ChecklistCategory)

    var id: String {
        switch self {
        case .home: return "home"
        case .sync: return "sync"
        case .setupHeading: return "setup-heading"
        case .category(let c): return c.rawValue
        }
    }

    var title: String {
        switch self {
        case .home: return "Home"
        case .sync: return "Sync"
        case .setupHeading: return "Setup"
        case .category(let c): return Style.title(c)
        }
    }

    var icon: String {
        switch self {
        case .home: return "user-home-symbolic"
        case .sync: return "emblem-synchronizing-symbolic"
        case .setupHeading: return ""
        case .category(let c): return Style.icon(c)
        }
    }

    var tint: String {
        switch self {
        case .home: return "tint-blue"
        case .sync: return "tint-purple"
        case .setupHeading: return ""
        case .category(let c): return Style.tint(c)
        }
    }
}

struct MainView: View {
    var app: AdwaitaApp
    var window: AdwaitaWindow

    @State var selection: Destination = .home
    @State var checklist: Checklist?
    @State var apps: [String: DesktopEntry] = [:]
    @State var warnings: [String] = []
    @State var scanning = false
    @State var scannedAt: Date?
    @State var saving = false
    @State var folder = AppFolder.backupFolder
    @State var snapshots: [Snapshot] = []
    @State var toast: Signal = .init()
    @State var toastText = ""
    @State var wide = true
    @State var showContent = false
    @State var restore = RestoreState()
    @State var sync = SyncState()
    @State var homePreview: HomePreview?
    @State var homeWide = true
    @State var showBackups = false
    @State var showRestore = false
    @State var preferences = false
    @State var update = UpdateState()
    @State var vault = VaultState()
    @State var autoBackupOn = SystemdAutoBackup().status != nil

    var destinations: [Destination] {
        let categories = checklist.map { LinuxChecklist.categories(in: $0) } ?? []
        return [.home, .sync] + (categories.isEmpty ? [] : [.setupHeading]) + categories.map { .category($0) }
    }

    var view: Body {
        NavigationSplitView {
            sidebar
                .navigationTitle("Cairn")
        } content: {
            content
                .navigationTitle(selection.title)
        }
        .collapsed(!wide)
        .showContent($showContent)
        .breakpoint(minWidth: 680, matches: $wide)
        .toast(toastText, signal: $toast)
        .dialog(visible: $showBackups, title: "Backups", width: 640, height: 720) {
            SnapshotsPage(snapshots: snapshots, folder: folder, chooseFolder: { onMainLoop { chooseBackupFolder() } })
                .topToolbar { HeaderBar.empty() }
        }
        .dialog(visible: $showRestore, title: "Restore", width: 760, height: 820) {
            RestorePage(snapshots: restoreChoices, state: restore,
                        select: { id in restore.snapshotID = id; restore.file = nil; restore.phase = .idle; restore.report = nil },
                        clearFile: { restore.file = nil; restore.phase = .idle; restore.report = nil },
                        preview: { onMainLoop { runRestore(apply: false) } },
                        askToApply: { restore.confirm = true })
                .topToolbar { HeaderBar.empty() }
            .alertDialog(visible: Binding { restore.confirm } set: { restore.confirm = $0 },
                         heading: "Apply This Restore?",
                         body: "Cairn will make the \(restore.report?.changeCount ?? 0) changes in the preview: add software sources, install apps and change settings. It asks for your password first. A file it replaces is kept with .before-cairn added to its name.")
            .response("Cancel", role: .close) { }
            .response("Apply", appearance: .suggested, role: .default) { onMainLoop { runRestore(apply: true) } }
        }
        .dialog(visible: Binding { vault.step != nil } set: { if !$0 { onMainLoop { closeVault() } } },
                title: vault.title, width: 520, height: 480) {
            VaultPage(state: $vault, folder: folder, actions: vaultActions)
                .topToolbar { HeaderBar.empty() }
        }
        .preferencesDialog(visible: $preferences)
        .preferencesPage("General", icon: .custom(name: "emblem-system-symbolic")) { page in
            page
                .group("Backups") {
                    ActionRow("Backup folder")
                        .subtitle(BackupFolder.displayPath(folder))
                        .suffix {
                            // The chooser opens over Preferences: closing Preferences in the same
                            // update as opening the chooser crashed in GTK while it tore the window down.
                            Button("Change…") { onMainLoop { chooseBackupFolder() } }
                                .flat()
                                .valign(.center)
                        }
                    ActionRow("Backups found")
                        .subtitle(snapshots.isEmpty ? "None in this folder yet"
                                  : "\(snapshots.count) in this folder, from \(Set(snapshots.map(\.info.device)).count) computer\(Set(snapshots.map(\.info.device)).count == 1 ? "" : "s")")
                    SwitchRow("Back up automatically", isOn: Binding { autoBackupOn } set: { on in
                        onMainLoop { setAutoBackup(on) }
                    })
                    .subtitle("Daily, after you log in, and soon after your apps or settings change. Only saves when something changed.")
                    ActionRow("Find backups automatically")
                        .subtitle("Cairn looks for backups in the backup folder, including ones from your other computers.")
                }
                .group("Sync") {
                    ActionRow("Sync")
                        .subtitle(sync.enabled ? "On, through " + (sync.folder.map { BackupFolder.displayPath($0) } ?? "the backup folder") : "Off")
                        .suffix {
                            Button("Open Sync") { preferences = false; onMainLoop { go(.sync) } }
                                .flat()
                                .valign(.center)
                        }
                }
                .group("Updates") {
                    ActionRow("Cairn updates")
                        .subtitle(update.preferencesText)
                        .suffix {
                            Button("Check for Updates") { onMainLoop { checkForUpdates() } }
                                .flat()
                                .valign(.center)
                                .insensitive([.checking, .installing].contains(update.phase))
                        }
                }
        }
        .css { Style.css }
        .onAppear {
            Style.addIconSearchPath()
            WindowShot.scheduleIfRequested(select: { page in
                switch page {
                case "backups": showBackups = true
                case "restore": showRestore = true
                case "restore-preview": homeActions.previewLatest(); onMainLoop { openRestore() }
                case "sync": selection = .sync
                case "vault": selection = .category(.sensitive); openVault()
                // A made-up key, to see the screen without creating a vault.
                case "vault-recovery": selection = .category(.sensitive); vault.step = .recovery("ABCD-EFGH-JKLM-NPQR-STUV-WXYZ-2345-6789")
                case "home": selection = .home
                default: if let c = ChecklistCategory(rawValue: page) { selection = .category(c) }
                }
            })
            // After the first frame: state set while the view is first built is lost.
            onMainLoop {
                loadSnapshots()
                scan()
                loadSync()
                checkForUpdatesOnLaunch()
                // Three cards across from about 900 pixels of window.
                WindowWidth.watch { width in
                    let wide = width >= 900
                    if wide != homeWide { homeWide = wide }
                }
            }
        }
    }

    /// Preferences' Change…: pick the backup folder (a NAS share works too).
    func chooseBackupFolder() {
        FileChooser.chooseFolder(title: "Choose a Backup Folder", accept: "Use This Folder", initial: folder) { url in
            folder = url
            AppFolder.backupFolder = url
            loadSnapshots()
            if let device = checklist?.source.device.name { refreshVault(device: device) }
        }
    }

    func go(_ d: Destination) {
        selection = d
        showContent = true
    }

    // MARK: Sidebar

    @ViewBuilder var sidebar: Body {
        VStack {
            deviceHeader
            ScrollView {
                List(destinations, id: \.id, selection: Binding { selection.id } set: { id in
                    if let d = destinations.first(where: { $0.id == id }), d != selection, d != .setupHeading { go(d) }
                }) { d in
                    sidebarRow(d)
                }
                .sidebarStyle()
            }
            .hscrollbarPolicy(.never)
            .vexpand()
            selectedMeter
        }
        .topToolbar {
            HeaderBar.empty()
                .headerBarTitle { WindowTitle(subtitle: "", title: "Cairn") }
        }
    }

    var deviceHeader: AnyView {
        HStack(spacing: 12) {
            Symbol(icon: .custom(name: "computer-symbolic"))
                .pixelSize(22)
                .style("device-icon")
            VStack {
                Text(checklist?.source.device.name ?? "This computer")
                    .ellipsize()
                    .heading()
                    .halign(.start)
                Text(checklist?.source.device.osTitle ?? "Linux")
                    .ellipsize()
                    .caption()
                    .dimLabel()
                    .halign(.start)
            }
            .valign(.center)
        }
        .padding(16, [.leading, .trailing])
        .padding(8, [.top, .bottom])
    }

    func sidebarRow(_ d: Destination) -> AnyView {
        if d == .setupHeading { return sidebarHeading(d.title) }
        return HStack(spacing: 12) {
            Symbol(icon: .custom(name: d.icon))
                .pixelSize(16)
                .style("tile")
                .style(d.tint)
            Text(d.title)
                .ellipsize()
                .halign(.start)
                .hexpand()
            Text(badge(d))
                .style("count-badge")
                .numeric()
                .visible(!badge(d).isEmpty)
        }
        .padding(6, [.top, .bottom])
        .padding(4, [.leading, .trailing])
    }

    /// A section title in the sidebar, like GNOME's: small and dim. Its list row
    /// can't be selected or activated, so it never takes the highlight.
    func sidebarHeading(_ title: String) -> AnyView {
        Text(title)
            .captionHeading()
            .dimLabel()
            .halign(.start)
            .padding(14, [.top])
            .padding(2, [.bottom])
            .padding(6, [.leading])
            .inspect { storage, _ in
                guard let widget = storage.opaquePointer else { return }
                var parent = gtk_widget_get_parent(UnsafeMutablePointer<GtkWidget>(widget))
                while let p = parent, g_type_check_instance_is_a(UnsafeMutablePointer<GTypeInstance>(OpaquePointer(p)), gtk_list_box_row_get_type()) == 0 {
                    parent = gtk_widget_get_parent(p)
                }
                if let row = parent {
                    gtk_list_box_row_set_selectable(UnsafeMutableRawPointer(row).assumingMemoryBound(to: GtkListBoxRow.self), 0)
                    gtk_list_box_row_set_activatable(UnsafeMutableRawPointer(row).assumingMemoryBound(to: GtkListBoxRow.self), 0)
                    gtk_widget_set_focusable(row, 0)
                    gtk_widget_add_css_class(row, "sidebar-heading")
                }
            }
    }

    func badge(_ d: Destination) -> String {
        switch d {
        case .home: return ""
        case .sync: return sync.incomingCount > 0 ? "\(sync.incomingCount)" : ""
        case .setupHeading: return ""
        case .category(let c): return checklist.map { "\($0.count(in: c).total)" } ?? ""
        }
    }

    var selectedMeter: AnyView {
        let checked = checklist?.checkedCount ?? 0, total = checklist?.items.count ?? 0
        return VStack(spacing: 10) {
            HStack {
                Text("Selected for backup")
                    .captionHeading()
                    .halign(.start)
                    .hexpand()
                Text("\(checked) of \(total)")
                    .caption()
                    .numeric()
                    .dimLabel()
            }
            ProgressBar(value: Double(checked), total: Double(max(total, 1)))
                .style("teal-progress")
        }
        .padding(14)
        .inCard("card")
        .padding(12)
    }

    // MARK: Content

    @ViewBuilder var content: Body {
        VStack {
            Banner(update.bannerText, visible: update.bannerVisible)
                .button(update.bannerButton) { onMainLoop { updateBannerClicked() } }
            HomePage(data: homeData, actions: homeActions)
                .visible(selection == .home)
            SyncPage(state: sync, actions: syncActions)
                .visible(selection == .sync)
                .alertDialog(visible: Binding { sync.confirm } set: { sync.confirm = $0 },
                             heading: "Apply Changes from Your Other Computers?",
                             body: "Cairn will make the \(sync.report?.changeCount ?? 0) changes in the preview on this computer. It asks for your password first.")
                .response("Cancel", role: .close) { }
                .response("Apply", appearance: .suggested, role: .default) { onMainLoop { runSyncRestore(apply: true) } }
            ForEach(destinations.compactMap { d -> ChecklistCategory? in
                if case .category(let c) = d { return c } else { return nil }
            }, id: \.self) { category in
                CategoryPage(checklist: $checklist, apps: apps, category: category, vault: vault,
                             vaultButtons: VaultButtons(open: { onMainLoop { openVault() } },
                                                        lock: { onMainLoop { lockVault() } },
                                                        remember: { onMainLoop { rememberVaultKey() } },
                                                        change: { onMainLoop { openChangeVaultPassword() } },
                                                        forget: { onMainLoop { forgetVaultKey() } },
                                                        save: { refs in onMainLoop { saveSecrets(refs) } }))
                    .visible(selection == .category(category))
            }
        }
        .vexpand()
        .topToolbar {
            HeaderBar {
                Button(icon: .custom(name: "view-refresh-symbolic")) { onMainLoop { scan() } }
                    .tooltip("Scan again")
                    .insensitive(scanning || saving)
            } end: {
                Spinner()
                    .visible(scanning || saving)
            }
            .headerBarTitle {
                WindowTitle(subtitle: subtitle, title: selection.title)
            }
        }
    }

    var subtitle: String {
        if scanning { return "Scanning…" }
        if saving { return "Saving…" }
        guard let list = checklist else { return "" }
        switch selection {
        case .home: return scannedAt.map { "Scanned at " + Style.time($0) } ?? ""
        case .setupHeading: return ""
        case .sync: return sync.enabled ? HomeCardText.syncStatus(on: true, syncing: sync.phase == .syncing, pending: sync.incomingCount, lastSync: sync.lastSync) : "Off"
        case .category(let c):
            let n = list.count(in: c)
            return "\(n.checked) of \(n.total) selected"
        }
    }

    // MARK: Actions

    /// Scans off the main loop (it runs apt, flatpak, snap, gsettings), then
    /// shows the checklist with last time's unchecked items still unchecked.
    func scan() {
        guard !scanning else { return }
        scanning = true
        let folder = folder
        Task.detached {
            let report = SetupScanner().scan()
            let excluded = BackupRun(folder: folder).previousExclusions(device: report.manifest.device.name)
            var list = Checklist(manifest: report.manifest)
            for id in excluded { list.setChecked(id, false) }
            let result = list
            var found: [String: DesktopEntry] = [:]
            for item in result.items {
                if let p = ItemLabels.package(itemID: item.id), let entry = DesktopEntries.lookup(kind: p.kind, id: p.id) {
                    found[item.id] = entry
                }
            }
            let entries = found
            onMainLoop {
                checklist = result
                refreshVault(device: result.source.device.name)
                apps = entries
                warnings = report.warnings
                scannedAt = Date()
                scanning = false
                refreshHomePreview()
            }
        }
    }

    func backUp(to target: URL? = nil) {
        guard let list = checklist, !saving else { return }
        saving = true
        let folder = target ?? folder
        let excluded = VaultText.excluded(list, captured: vault.captured)
        Task.detached {
            let message: String
            do {
                let result = try BackupRun(folder: folder).run(list.exportManifest(), excluded: excluded, trigger: .manual)
                message = BackupMessages.describe(result.outcome, folder: folder)
            } catch {
                message = "Couldn't save the backup: \(error.localizedDescription)"
            }
            onMainLoop {
                saving = false
                toastText = message
                toast.signal()
                loadSnapshots()
            }
        }
    }

    /// Snapshots a restore can use: this computer's first, then the others in the folder.
    var restoreChoices: [Snapshot] {
        let me = checklist?.source.device.name ?? ""
        return snapshots.filter { $0.info.device == me } + snapshots.filter { $0.info.device != me }
    }

    /// The vault key this computer remembers (GNOME keyring), when there are secrets to restore.
    nonisolated static func rememberedVaultKey(for secrets: SecretsFile, near manifest: URL, fallback: URL) -> VaultKey? {
        guard !secrets.secrets.isEmpty,
              let envelope = try? VaultStore.read(in: VaultStore.folder(near: manifest, fallback: fallback)) else { return nil }
        return Vault.cachedKey(for: envelope, cache: PlatformVaultKeyCache.make())
    }

    /// Runs the kit for the chosen snapshot: a dry run, or for real with the
    /// password asked by Cairn's own window (sudo -A).
    func runRestore(apply: Bool) {
        let file = restore.file
        let snapshot = restoreChoices.first(where: { $0.id == restore.snapshotID }) ?? restoreChoices.first
        guard !restore.running, file != nil || snapshot != nil else { return }
        if file == nil { restore.snapshotID = snapshot?.id }
        restore.phase = apply ? .applying : .previewing
        restore.lastLine = ""
        let folder = folder
        Task.detached {
            var helper: URL?
            defer { if let helper { try? FileManager.default.removeItem(at: helper) } }
            do {
                let manifest = try file.map { try ManifestCoder.read(from: $0) } ?? SnapshotStore(root: folder).manifest(of: snapshot!)
                var askpass: String?
                if apply {
                    let h = try Askpass.helper()
                    askpass = h.path
                    helper = h.folder
                }
                // Fonts and saved secrets kept beside the backup. Secrets need the vault key
                // this computer remembers (the app has no unlock window yet); without it they're skipped.
                let manifestURL = file ?? snapshot!.manifestURL
                let secrets = VaultStore.secrets(beside: manifestURL)
                let key = Self.rememberedVaultKey(for: secrets, near: manifestURL, fallback: folder)
                let result = try LinuxRestoreRun(manifest: manifest, fontsFolder: FontStore.folder(near: manifestURL),
                                                 secrets: secrets, vaultKey: key)
                    .run(apply: apply, askpass: askpass) { line in
                    guard line.hasPrefix("  ") else { return }
                    onMainLoop { restore.lastLine = line }
                }
                onMainLoop {
                    restore.report = result.report
                    restore.doByHand = result.doByHand
                    restore.phase = apply ? .applied : .previewed
                    if apply {
                        toastText = result.report.failed.isEmpty ? "Restore finished" : "Restore finished with problems"
                        toast.signal()
                        // This computer just changed: scan it again, which also redoes the card's comparison.
                        scan()
                    }
                }
            } catch {
                let message = "Couldn't run the restore: \(error.localizedDescription)"
                onMainLoop { restore.phase = .failed(message) }
            }
        }
    }

    // MARK: Home

    var mySnapshots: [Snapshot] {
        let me = checklist?.source.device.name ?? ""
        return snapshots.filter { $0.info.device == me }
    }

    var homeData: HomeData {
        HomeData(checklist: checklist, scanning: scanning, scannedAt: scannedAt, saving: saving, folder: folder,
                 myBackups: mySnapshots, allBackups: snapshots, preview: homePreview, sync: sync, warnings: warnings,
                 threeAcross: homeWide, autoBackup: autoBackupOn)
    }

    var homeActions: HomeActions {
        HomeActions(open: go,
                    preferences: { preferences = true },
                    backUp: { backUp() },
                    backUpTo: {
                        onMainLoop {
                            FileChooser.chooseFolder(title: "Back Up To", accept: "Back Up Here", initial: folder) { url in backUp(to: url) }
                        }
                    },
                    showLastBackup: { if let s = mySnapshots.first { Self.openInFiles(s.url) } },
                    openFolder: { Self.openInFiles(folder) },
                    changeFolder: { onMainLoop { chooseBackupFolder() } },
                    applyPreset: { preset in checklist?.apply(preset) },
                    scanAgain: { onMainLoop { scan() } },
                    previewLatest: { if let s = restoreChoices.first { previewSnapshot(s) } },
                    preview: { previewSnapshot($0) },
                    chooseBackupFile: {
                        onMainLoop {
                            FileChooser.chooseFile(title: "Choose a Backup File", accept: "Preview", initial: folder) { url in previewFile(url) }
                        }
                    },
                    showPreviewInFiles: {
                        if let p = homePreview { Self.openInFiles(p.snapshot?.url ?? p.file?.deletingLastPathComponent() ?? folder) }
                    },
                    clearPreview: { homePreview = nil },
                    refreshBackups: { loadSnapshots() },
                    viewChanges: { openRestore() },
                    openBackups: { showBackups = true },
                    openSync: { onMainLoop { go(.sync) } },
                    syncNow: { onMainLoop { syncNow() } },
                    turnOffSync: { setSync(false) })
    }

    static func openInFiles(_ url: URL) {
        g_app_info_launch_default_for_uri(url.absoluteString, nil, nil)
    }

    /// The Restore card's quick comparison: the backup against this scan, the
    /// same BackupComparison the Mac uses, so the numbers match.
    func previewSnapshot(_ s: Snapshot) {
        guard let current = checklist?.source else { return }
        let folder = folder
        Task.detached {
            guard let backup = try? SnapshotStore(root: folder).manifest(of: s) else { return }
            let c = BackupComparison(backup: backup, current: current)
            let name = BackupMessages.date(s.info.created) + " · " + s.info.device
            onMainLoop { homePreview = HomePreview(snapshot: s, file: nil, name: name, comparison: c) }
        }
    }

    /// After a scan, the Restore card's comparison is redone against the new scan,
    /// so it never shows numbers from before a restore.
    func refreshHomePreview() {
        guard let p = homePreview else { return }
        if let s = p.snapshot { previewSnapshot(s) } else if let f = p.file { previewFile(f) }
    }

    func previewFile(_ url: URL) {
        guard let current = checklist?.source else { return }
        do {
            let backup = try ManifestCoder.read(from: url)
            homePreview = HomePreview(snapshot: nil, file: url, name: url.lastPathComponent,
                                      comparison: BackupComparison(backup: backup, current: current))
        } catch {
            toastText = "That isn't a Cairn backup: \(error.localizedDescription)"
            toast.signal()
        }
    }

    /// "View Changes": the Restore page with the previewed backup, previewing.
    func openRestore() {
        if let p = homePreview {
            restore.snapshotID = p.snapshot?.id
            restore.file = p.file
        }
        restore.phase = .idle
        restore.report = nil
        showRestore = true
        onMainLoop { runRestore(apply: false) }
    }

    func loadSnapshots() {
        snapshots = SnapshotStore(root: folder).list()
    }
}

// MARK: - Category

/// One checklist category: a switch for the whole category, then each group
/// (Flatpak apps, Snaps, ...) as its own list with a switch per item.
/// (Not expander rows: adwaita-swift drops the switches' handlers inside them.)
/// What the Sensitive page's vault buttons do.
struct VaultButtons {
    var open: () -> Void
    var lock: () -> Void
    var remember: () -> Void
    var change: () -> Void
    var forget: () -> Void
    var save: ([String]) -> Void
}

struct CategoryPage: View {
    @Binding var checklist: Checklist?
    var apps: [String: DesktopEntry]
    var category: ChecklistCategory
    var vault: VaultState
    var vaultButtons: VaultButtons

    var view: Body {
        if let list = checklist {
            let count = list.count(in: category)
            ScrollView {
                Clamp()
                    .maximumSize(720)
                    .child {
                        VStack(spacing: 24) {
                            PageHeader(title: Style.title(category), blurb: Style.blurb(category),
                                       icon: Style.icon(category), tint: Style.tint(category))
                            if category == .sensitive {
                                if list.isLocked(.sensitive) { lockedNotice } else { secretsBar(list) }
                            }
                            Form {
                                SwitchRow("Include all", isOn: Binding {
                                    checklist?.state(of: category) == .on
                                } set: { on in
                                    checklist?.setAll(in: category, to: on)
                                })
                                .subtitle("\(count.checked) of \(count.total) selected")
                            }
                            .insensitive(list.isLocked(category))
                            ForEach(list.groups(in: category).map(\.name), id: \.self) { group in
                                groupSection(list, group: group)
                            }
                        }
                        .padding(24, [.leading, .trailing])
                        .padding(28, [.top, .bottom])
                    }
            }
            .hscrollbarPolicy(.never)
            .vexpand()
        }
    }

    func groupSection(_ list: Checklist, group: String) -> AnyView {
        let items = list.groups(in: category).first { $0.name == group }?.items ?? []
        return FormSection(group) {
            Form {
                ForEach(items.map(\.id), id: \.self) { id in
                    itemRow(items.first { $0.id == id }!)
                }
            }
        }
        .insensitive(list.isLocked(category))
    }

    /// Sensitive items are locked until the backup folder has a vault.
    var lockedNotice: AnyView {
        HStack(spacing: 14) {
            Symbol(icon: .custom(name: "system-lock-screen-symbolic"))
                .pixelSize(20)
                .style("tile")
                .style("tile-lg")
                .style("tint-orange")
                .valign(.start)
            VStack(spacing: 8) {
                Text("Sensitive items are encrypted")
                    .heading()
                    .halign(.start)
                Text(VaultText.lockedNotice(hasVault: vault.exists))
                    .wrap()
                    .dimLabel()
                    .halign(.start)
                Button(vault.exists ? "Unlock…" : "Set Password…") { vaultButtons.open() }
                    .suggested()
                    .halign(.start)
            }
            .hexpand()
        }
        .padding(16)
        .card()
    }

    /// How many secrets are saved, and the button that saves the checked ones.
    func secretsBar(_ list: Checklist) -> AnyView {
        let items = list.items(in: .sensitive)
        let saved = items.filter { vault.captured.contains(Checklist.ref(sensitiveID: $0.id)) }.count
        let toSave = VaultText.refsToSave(list, captured: vault.captured)
        return HStack(spacing: 12) {
            Symbol(icon: .custom(name: vault.key == nil ? "system-lock-screen-symbolic" : "changes-allow-symbolic"))
                .pixelSize(16)
                .valign(.center)
            VStack(spacing: 2) {
                Text(VaultText.savedCount(saved: saved, total: items.count))
                    .heading()
                    .halign(.start)
                Text("Check what you want backed up, then save it. Each secret is encrypted with your vault password.")
                    .wrap()
                    .caption()
                    .dimLabel()
                    .halign(.start)
            }
            .hexpand()
            Spinner()
                .visible(vault.capturing)
            Menu(icon: .default(icon: .openMenu)) {
                if vault.key == nil {
                    MenuButton("Unlock…") { vaultButtons.open() }
                } else {
                    MenuButton("Lock") { vaultButtons.lock() }
                }
                MenuButton("Change Password…") { vaultButtons.change() }
                if vault.isRemembered {
                    MenuButton("Forget on This Computer") { vaultButtons.forget() }
                } else if vault.key != nil && VaultPage.keyringAvailable {
                    MenuButton("Remember on This Computer") { vaultButtons.remember() }
                }
            }
            .valign(.center)
            Button(VaultText.saveButton(toSave.count)) { vaultButtons.save(toSave) }
                .suggested()
                .valign(.center)
                .insensitive(toSave.isEmpty || vault.capturing)
        }
        .padding(14)
        .card()
    }

    func itemRow(_ item: ChecklistItem) -> AnyView {
        let label = Style.label(for: item, apps: apps)
        return SwitchRow(label.title, isOn: Binding {
            checklist?.items.first { $0.id == item.id }?.isChecked ?? false
        } set: { on in
            checklist?.setChecked(item.id, on)
        })
        .subtitle(category == .sensitive && vault.captured.contains(Checklist.ref(sensitiveID: item.id))
                  ? "Saved, encrypted" : label.subtitle)
        .inspect { storage, _ in
            Style.setRowIcon(storage, name: label.icon, appIcon: label.isAppIcon, tint: Style.tint(category))
        }
    }
}

/// A page's title with its colored icon tile and a sentence about it.
struct PageHeader: View {
    var title: String
    var blurb: String
    var icon: String
    var tint: String

    var view: Body {
        HStack(spacing: 16) {
            Symbol(icon: .custom(name: icon))
                .pixelSize(24)
                .style("tile")
                .style("tile-xl")
                .style(tint)
                .valign(.center)
            VStack(spacing: 2) {
                Text(title)
                    .title2()
                    .halign(.start)
                Text(blurb)
                    .wrap()
                    .dimLabel()
                    .halign(.start)
            }
            .valign(.center)
            .hexpand()
        }
    }
}

// MARK: - Snapshots

struct SnapshotsPage: View {
    var snapshots: [Snapshot]
    var folder: URL
    var chooseFolder: () -> Void

    var view: Body {
        if snapshots.isEmpty {
            StatusPage("No Snapshots Yet", icon: .custom(name: "document-open-recent-symbolic"),
                       description: "Backups saved to \(BackupFolder.displayPath(folder)) show up here.") {
                Button("Choose Another Folder…") { chooseFolder() }
                    .pill()
                    .halign(.center)
            }
            .vexpand()
        } else {
            ScrollView {
                Clamp()
                    .maximumSize(720)
                    .child {
                        VStack(spacing: 24) {
                            PageHeader(title: "Snapshots",
                                       blurb: "Each backup is kept as a snapshot, so you can see what changed and go back.",
                                       icon: "document-open-recent-symbolic", tint: "tint-green")
                            FormSection(BackupFolder.displayPath(folder)) {
                                Form {
                                    ForEach(snapshots.map(\.id), id: \.self) { id in
                                        row(snapshots.first { $0.id == id }!, latest: id == snapshots.first?.id)
                                    }
                                }
                            }
                            .suffix {
                                Button("Change…") { chooseFolder() }
                                    .flat()
                                    .valign(.center)
                            }
                        }
                        .padding(24, [.leading, .trailing])
                        .padding(28, [.top, .bottom])
                    }
            }
            .hscrollbarPolicy(.never)
            .vexpand()
        }
    }

    func row(_ s: Snapshot, latest: Bool) -> AnyView {
        ActionRow(BackupMessages.date(s.info.created))
            .subtitle("\(s.info.device) · \(BackupMessages.summary(s.info.summary))")
            .prefix {
                Symbol(icon: .custom(name: latest ? "emblem-ok-symbolic" : "document-save-symbolic"))
                    .pixelSize(16)
                    .style("tile")
                    .style(latest ? "tint-green" : "tint-gray")
                    .valign(.center)
            }
            .suffix {
                Text("Latest")
                    .style("count-badge")
                    .style("badge-green")
                    .valign(.center)
                    .visible(latest)
            }
    }
}

// MARK: - Helpers

extension AnyView {
    /// Draws `style` (a card background) behind this view including its padding:
    /// adwaita-swift's padding is a margin, so styling the padded view itself
    /// would leave the content touching the card's edge.
    func inCard(_ style: String) -> AnyView {
        VStack { self }
            .style(style)
    }
}

// MARK: - Main loop

/// Runs `body` on GTK's main thread from any thread. `g_idle_add` is thread-safe;
/// adwaita-swift's `Idle` is main-actor-only, so it can't be called from a background task.
func onMainLoop(_ body: @escaping @MainActor () -> Void) {
    final class Box { let body: @MainActor () -> Void; init(_ b: @escaping @MainActor () -> Void) { body = b } }
    let context = Unmanaged.passRetained(Box(body)).toOpaque()
    g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, { pointer in
        guard let pointer else { return 0 }
        let box = Unmanaged<Box>.fromOpaque(pointer).takeRetainedValue()
        MainActor.assumeIsolated { box.body() }
        return 0 // G_SOURCE_REMOVE: run once
    }, context, nil)
}
