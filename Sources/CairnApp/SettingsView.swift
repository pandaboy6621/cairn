import CairnCore
import SwiftUI

/// Cairn ▸ Settings (⌘,), also opened from the gear on Home.
struct SettingsView: View {
    var body: some View {
        TabView {
            BackupSettings()
                .tabItem { Label("Backups", systemImage: "externaldrive") }
            UpdateSettings()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
            CommandLineSettings()
                .tabItem { Label("Command Line", systemImage: "terminal") }
        }
        .frame(width: 520)
    }
}

private struct BackupSettings: View {
    @Environment(AppModel.self) private var model
    // Plain State, not @State: the Command Line Tools lack SwiftUI's macro plugin.
    private let dropTarget = State(initialValue: false)
    private var isDropTarget: Bool { dropTarget.wrappedValue }

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                LabeledContent("Backup folder") {
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "folder.fill").foregroundStyle(.teal)
                            Text(BackupFolder.displayPath(model.backupFolder))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(isDropTarget ? 1 : 0.5)))
                        .overlay(RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(isDropTarget ? Color.teal : .clear, style: StrokeStyle(lineWidth: 2, dash: [5, 4])))
                        .dropDestination(for: URL.self) { urls, _ in
                            guard let folder = urls.first(where: \.hasDirectoryPath) else { return false }
                            model.backupFolder = folder
                            return true
                        } isTargeted: { dropTarget.wrappedValue = $0 }
                        .help("Drop a folder here to use it")

                        HStack {
                            Button("Choose…") { model.chooseBackupFolder() }
                            Button("Show in Finder") { model.showBackupFolder() }
                            if !model.isDefaultBackupFolder {
                                Button("Use Default") { model.resetBackupFolder() }
                            }
                        }
                        .controlSize(.small)
                    }
                }
            } footer: {
                Text("Back Up Now saves snapshots here, and Restore looks here for backups. A mounted NAS share works too. The default is Cairn's own folder in Application Support.")
                    .foregroundStyle(.secondary)
            }

            if !model.isDefaultBackupFolder { NASConnectSection(folder: model.backupFolder) }

            OldSnapshotsSection()

            Section {
                Toggle("Back up automatically", isOn: Binding(
                    get: { model.autoBackup != nil },
                    set: { model.setAutoBackup($0) }))
                Picker("Check every", selection: $model.autoBackupMinutes) {
                    ForEach(Self.intervals, id: \.minutes) { Text($0.title).tag($0.minutes) }
                }
                .disabled(model.autoBackup == nil)
            } footer: {
                Text("Cairn checks at login, on this schedule, and soon after Dock, Finder, keyboard or trackpad settings change. It saves a snapshot only when something changed. If the folder is a NAS share that isn't connected, snapshots wait on this Mac until it is.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Show Cairn in the menu bar", isOn: $model.showInMenuBar)
                Toggle("Open at login", isOn: Binding(get: { model.loginItem.isOn || model.loginItem.needsApproval },
                                                      set: { model.loginItem.set($0) }))
                if model.loginItem.needsApproval {
                    HStack {
                        Text("macOS needs you to allow Cairn in Login Items.").foregroundStyle(.orange)
                        Spacer()
                        Button("Open Login Items…") { model.loginItem.openSystemSettings() }
                    }
                    .font(.callout)
                }
                if let error = model.loginItem.error {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            } footer: {
                Text("Back up from the menu bar without opening the window. While it's showing, closing the window keeps Cairn running there. Opened at login, Cairn starts quietly in the menu bar.")
                    .foregroundStyle(.secondary)
            }
            .onAppear { model.loginItem.refresh() }

            Section {
                Toggle("Ask where to save each backup", isOn: $model.askWhereToSave)
                Toggle("Find backups in the backup folder automatically", isOn: $model.findBackupsAutomatically)
            } footer: {
                Text(foundSummary).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    static let intervals: [(minutes: Int, title: String)] = [
        (15, "15 minutes"), (30, "30 minutes"), (60, "Hour"), (180, "3 hours"), (360, "6 hours"), (1440, "Day"),
    ]

    private var foundSummary: String {
        guard model.findBackupsAutomatically else { return "Restore only uses files you choose or drop on it." }
        let n = model.foundBackups.count
        return n == 0 ? "No backups in this folder yet." : "\(n) backup\(n == 1 ? "" : "s") found. The newest is offered on the Restore card."
    }
}

/// The `cairn` command: on the PATH by itself, with a way to take it off.
private struct CommandLineSettings: View {
    @AppStorage(CLIInstaller.autoInstallKey) private var autoInstall = true
    private let state = State(initialValue: CLIInstaller().state())
    private let message = State(initialValue: String?.none)

    var body: some View {
        Form {
            Section {
                LabeledContent("cairn command") {
                    Text(summary).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    Spacer()
                    if case .installed(_, _, false) = state.wrappedValue {
                        Button("Remove") { remove() }
                    } else {
                        Button("Install") { install() }.disabled(AppUpdater.installedApp() == nil)
                    }
                }
                if let m = message.wrappedValue { Text(m).font(.callout).foregroundStyle(.secondary) }
            }
            Section {
                Toggle("Keep the cairn command installed", isOn: $autoInstall)
            } footer: {
                Text(AppUpdater.installedApp() == nil
                     ? "This copy of Cairn isn't in an Applications folder, so it doesn't install the command."
                     : "When Cairn opens it adds cairn to your PATH, pointing at the copy inside this app so it updates with it. It uses ~/.local/bin (adding it to your shell's PATH if needed) or /usr/local/bin. No admin password.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var summary: String {
        switch state.wrappedValue {
        case .notInstalled: return "Not installed"
        case .installed(let link, _, let broken): return broken ? "\(BackupFolder.displayPath(link)) (app moved)" : BackupFolder.displayPath(link)
        case .taken(let link): return "\(BackupFolder.displayPath(link)) belongs to something else"
        }
    }

    private func install() {
        guard let app = AppUpdater.installedApp() else { return }
        do {
            let done = try CLIInstaller().install(target: app.appendingPathComponent("Contents/MacOS/cairn"))
            autoInstall = true
            message.wrappedValue = done.addedPathTo == nil ? "Installed. Try `cairn --help` in Terminal."
                : "Installed. Open a new Terminal window, then try `cairn --help`."
        } catch {
            message.wrappedValue = error.localizedDescription
        }
        state.wrappedValue = CLIInstaller().state()
    }

    private func remove() {
        do {
            try CLIInstaller().remove()
            autoInstall = false
            message.wrappedValue = "Removed."
        } catch {
            message.wrappedValue = error.localizedDescription
        }
        state.wrappedValue = CLIInstaller().state()
    }
}

private struct UpdateSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var updates = model.updates
        Form {
            Section {
                LabeledContent("Version", value: Cairn.version)
                HStack {
                    Text(status).foregroundStyle(.secondary)
                    Spacer()
                    Button(updates.menuTitle.replacingOccurrences(of: "…", with: "")) { updates.menuAction() }
                        .disabled(updates.phase == .checking || isInstalling)
                }
            }
            Section {
                Toggle("Check for updates automatically", isOn: $updates.checksAutomatically)
                Toggle("Install updates automatically", isOn: $updates.installsAutomatically)
                    .disabled(!updates.checksAutomatically || !updates.canInstall)
            } footer: {
                Text(updates.canInstall
                     ? "Cairn checks GitHub a minute after it opens and every 6 hours. An update is installed only if it matches its checksum and code signature, never while a restore, scan or backup is running. If no window is open Cairn restarts on its own; otherwise it asks."
                     : "This copy of Cairn isn't in an Applications folder, so it only checks. Move it to Applications to install updates automatically.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var isInstalling: Bool {
        if case .installing = model.updates.phase { return true } else { return false }
    }

    private var status: String {
        switch model.updates.phase {
        case .checking: return "Checking…"
        case .upToDate: return "Cairn is up to date."
        case .available(let u): return "Cairn \(u.version) is available."
        case .installing(let u): return "Installing Cairn \(u.version)…"
        case .ready(let u): return "Cairn \(u.version) is installed. Restart to finish."
        case .failed(let why): return why
        case .idle:
            guard let last = model.updates.lastChecked else { return "Not checked yet." }
            return "Last checked " + last.formatted(.relative(presentation: .named)) + "."
        }
    }
}

/// How many snapshots to keep before the oldest are removed. Stored where `cairn`
/// and the automatic backups read it (`SnapshotRetention.Policy.saved`).
private struct NASConnectSection: View {
    let folder: URL
    @AppStorage(NASAutoMount.enabledKey) private var enabled = false

    private var share: String? {
        NASAutoMount.share(for: folder, remembered: NASAutoMount.remembered, syncFolder: SyncLocal().folder())
            .map(NASAutoMount.display)
    }

    var body: some View {
        Section {
            Toggle("Connect the NAS when it's reachable", isOn: $enabled)
            if enabled {
                LabeledContent("Share", value: share ?? "Not known yet")
            }
        } footer: {
            Text(share == nil && enabled
                 ? "Cairn learns which share the backup folder is on the next time it backs up while the share is connected."
                 : "When the backup folder is missing, each backup first checks whether the NAS answers, at home or through a VPN like WireGuard, Twingate or Teleport, and connects the share using the password saved in your Keychain. If it doesn't answer, the backup waits on this Mac as usual.")
                .foregroundStyle(.secondary)
        }
    }
}

private struct OldSnapshotsSection: View {
    @AppStorage(SnapshotRetention.Policy.keepKey) private var keep = 0
    @AppStorage(SnapshotRetention.Policy.maxMBKey) private var maxMB = 0
    static let sizes = [100, 250, 500, 1000, 5000]

    var body: some View {
        Section {
            Toggle("Remove old snapshots automatically", isOn: Binding(
                get: { keep > 0 || maxMB > 0 },
                set: { on in
                    if on { keep = keep > 0 ? keep : 50 } else { keep = 0; maxMB = 0 }
                }))
            if keep > 0 || maxMB > 0 {
                Stepper(value: Binding(get: { max(keep, SnapshotRetention.minimumKept) }, set: { keep = $0 }),
                        in: SnapshotRetention.minimumKept...1000, step: keep >= 100 ? 50 : 10) {
                    LabeledContent("Keep the newest", value: "\(max(keep, SnapshotRetention.minimumKept)) snapshots")
                }
                Picker("And keep them under", selection: $maxMB) {
                    Text("Any size").tag(0)
                    ForEach(Self.sizes, id: \.self) { mb in
                        Text(mb >= 1000 ? "\(mb / 1000) GB" : "\(mb) MB").tag(mb)
                    }
                }
            }
        } footer: {
            Text("After each backup, this Mac's oldest snapshots over the limit are removed from the backup folder. The newest 3 are always kept, and other computers' snapshots are never touched. Snapshots are small (about 100 KB each), so a limit mainly keeps the list tidy.")
                .foregroundStyle(.secondary)
        }
    }
}
