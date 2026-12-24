import CairnCore
import Observation
import SwiftUI

/// The snapshots in the backup folder (and waiting on this Mac), and what changed in each.
@MainActor @Observable
final class HistoryModel {
    struct Entry: Identifiable, Equatable, Sendable {
        var snapshot: Snapshot
        /// Still on this Mac, waiting for the backup folder.
        var waiting: Bool
        var id: String { snapshot.info.device + "/" + snapshot.id + (waiting ? "/waiting" : "") }
    }

    var entries: [Entry] = []
    var device: String?
    var selected: String? { didSet { if selected != oldValue { loadChanges() } } }
    /// The selected snapshot's changes; nil while loading.
    var changes: [HistorySection]?
    var problem: String?
    var isLoading = false

    var devices: [String] { Array(Set(entries.map(\.snapshot.info.device))).sorted() }
    var shown: [Entry] { entries.filter { device == nil || $0.snapshot.info.device == device } }
    var current: Entry? { entries.first { $0.id == selected } }

    func reload(_ model: AppModel) {
        let run = BackupRun(folder: model.backupFolder)
        isLoading = true
        Task {
            let (found, here) = await Task.detached(priority: .userInitiated) {
                let all = run.queueStore.list().map { Entry(snapshot: $0, waiting: true) }
                    + run.store.list().map { Entry(snapshot: $0, waiting: false) }
                return (all.sorted { $0.snapshot.info.created > $1.snapshot.info.created }, SetupScanner().device().name)
            }.value
            guard model.backupFolder == run.folder else { return }
            entries = found
            isLoading = false
            if device == nil || !devices.contains(device!) { device = devices.contains(here) ? here : devices.first }
            if current == nil { selected = shown.first?.id }
        }
    }

    private func loadChanges() {
        changes = nil
        problem = nil
        guard let entry = current else { return }
        // The one before it: its recorded parent, or if that was cleaned up, the next older one.
        let older = entries.filter { $0.snapshot.info.device == entry.snapshot.info.device && $0.snapshot.info.created < entry.snapshot.info.created }
        guard let before = older.first(where: { $0.snapshot.id == entry.snapshot.info.parent }) ?? older.first else {
            changes = []
            problem = "This is the oldest backup kept, so there’s nothing to compare it with."
            return
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try HistoryText.sections(ManifestDiff.between(ManifestCoder.read(from: before.snapshot.manifestURL),
                                                                      ManifestCoder.read(from: entry.snapshot.manifestURL))) }
            }.value
            guard selected == entry.id else { return }
            switch result {
            case .success(let s):
                changes = s
                if s.isEmpty { problem = "No items were added, removed or changed. Saved secrets may have been updated." }
            case .failure(let error):
                changes = []
                problem = "Couldn’t read this backup: \(error.localizedDescription)"
            }
        }
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let history = model.history
        Group {
            if history.entries.isEmpty {
                if history.isLoading {
                    ProgressView("Reading backups…")
                } else {
                    ContentUnavailableView("No backups yet", systemImage: "clock.arrow.circlepath",
                                           description: Text("Each backup shows up here with what changed since the one before."))
                }
            } else {
                HStack(spacing: 0) {
                    BackupList().frame(width: 270)
                    Divider()
                    BackupChanges().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { history.reload(model) }
    }
}

private struct BackupList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let history = model.history
        VStack(spacing: 0) {
            if history.devices.count > 1 {
                Picker("Computer", selection: Binding(get: { history.device ?? "" }, set: {
                    history.device = $0
                    history.selected = history.shown.first?.id
                })) {
                    ForEach(history.devices, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .padding(10)
                Divider()
            }
            List(selection: Binding(get: { history.selected }, set: { history.selected = $0 })) {
                ForEach(history.shown) { entry in
                    let info = entry.snapshot.info
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.created.formatted(date: .abbreviated, time: .shortened)).font(.callout.weight(.medium))
                        Text(HistoryText.summary(info.summary)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if entry.waiting {
                            Label("Waiting for the backup folder", systemImage: "clock").font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .padding(.vertical, 3)
                    .tag(entry.id)
                }
            }
            .listStyle(.inset)
        }
    }
}

private struct BackupChanges: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let history = model.history
        if let entry = history.current {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.snapshot.info.created.formatted(date: .long, time: .shortened)).font(.title3.weight(.semibold))
                        Text("\(entry.snapshot.info.device) · \(entry.snapshot.info.trigger == .auto ? "automatic" : "backed up by you")")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { model.showInFinder(entry.snapshot.manifestURL) } label: { Image(systemName: "folder") }
                        .help("Show this backup in Finder")
                    Button("Compare with This Mac…") { model.previewRestore(entry.snapshot.manifestURL) }
                        .disabled(model.checklist == nil || model.isScanning)
                        .help("See what restoring this backup would change. Nothing is changed yet.")
                }
                .padding(18)
                Divider()
                if let changes = history.changes {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if let problem = history.problem {
                                Text(problem).foregroundStyle(.secondary)
                            }
                            ForEach(changes) { ChangeSection(section: $0).id(entry.id + $0.id) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            ContentUnavailableView("Choose a backup", systemImage: "clock.arrow.circlepath")
        }
    }
}

private struct ChangeSection: View {
    let section: HistorySection
    /// Rows shown before "Show All".
    private static let short = 10
    // Plain State, not @State: the Command Line Tools lack SwiftUI's macro plugin.
    private let showAll = State(initialValue: false)

    init(section: HistorySection) { self.section = section }

    var body: some View {
        let long = section.changes.count > Self.short + 2
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(section.title).font(.headline)
                CountBadge(text: "\(section.changes.count)")
            }
            ForEach(long && !showAll.wrappedValue ? Array(section.changes.prefix(Self.short)) : section.changes) { change in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbol(change.kind)).foregroundStyle(color(change.kind)).font(.caption)
                    Text(change.text)
                    if let detail = change.detail {
                        Text(detail).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .font(.callout)
                .textSelection(.enabled)
                .help(change.raw)
                .accessibilityLabel("\(change.kind.rawValue): \(change.text) \(change.detail ?? "")")
            }
            if long {
                Button(showAll.wrappedValue ? "Show Fewer" : "Show All \(section.changes.count)") { showAll.wrappedValue.toggle() }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
    }

    private func symbol(_ kind: HistoryChange.Kind) -> String {
        switch kind {
        case .added: return "plus.circle.fill"
        case .removed: return "minus.circle.fill"
        case .changed: return "pencil.circle.fill"
        }
    }

    private func color(_ kind: HistoryChange.Kind) -> Color {
        switch kind {
        case .added: return .green
        case .removed: return .red
        case .changed: return .blue
        }
    }
}
