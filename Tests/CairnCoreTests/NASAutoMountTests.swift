import Foundation
import Testing
@testable import CairnCore

@Suite struct NASAutoMountTests {
    let remembered = NASAutoMount.Remembered(address: "smb://alex@nas.example/Home", mountPath: "/Volumes/Home")

    @Test func findsTheShareForAFolderUnderItsMount() {
        let folder = URL(fileURLWithPath: "/Volumes/Home/Backups/Cairn", isDirectory: true)
        #expect(NASAutoMount.share(for: folder, remembered: remembered, syncFolder: nil) == "smb://alex@nas.example/Home")
        // "/Volumes/HomeMovies" isn't under "/Volumes/Home".
        #expect(NASAutoMount.share(for: URL(fileURLWithPath: "/Volumes/HomeMovies/Cairn"), remembered: remembered, syncFolder: nil) == nil)
        #expect(NASAutoMount.share(for: URL(fileURLWithPath: "/Users/alex/Backups"), remembered: remembered, syncFolder: nil) == nil)
    }

    @Test func fallsBackToTheSyncFoldersShare() {
        let sync = SyncFolder(path: "/Volumes/Home/Backups/Cairn", share: "smb://alex:pw@nas.example/Home")
        let folder = URL(fileURLWithPath: "/Volumes/Home/Backups/Cairn", isDirectory: true)
        #expect(NASAutoMount.share(for: folder, remembered: nil, syncFolder: sync) == "smb://alex@nas.example/Home")
        #expect(NASAutoMount.share(for: URL(fileURLWithPath: "/Volumes/Other"), remembered: nil, syncFolder: sync) == nil)
    }

    @Test func checksTheFileSharingPort() {
        #expect(NASAutoMount.endpoint("smb://alex@nas.example/Home")! == ("nas.example", 445))
        #expect(NASAutoMount.endpoint("afp://nas.example/Home")! == ("nas.example", 548))
        #expect(NASAutoMount.endpoint("smb://nas.example:4455/Home")! == ("nas.example", 4455))
        #expect(NASAutoMount.endpoint("/Volumes/Home") == nil)
    }

    @Test func showsTheShareWithoutTheUserName() {
        #expect(NASAutoMount.display("smb://alex@nas.example/Home") == "smb://nas.example/Home")
    }

    private func tempDir(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("cairn-\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    private func manifest() -> Manifest {
        Manifest(device: Device(name: "test-mac", os: "macos", osVersion: "14.5"), created: Samples.date,
                 packages: [PackageItem(id: "git", kind: .formula, resolvers: ["brew": "git"])])
    }

    @Test func backupConnectsTheShareBeforeSaving() throws {
        let nas = tempDir("nas"), queue = tempDir("queue")
        defer { [nas, queue].forEach { try? FileManager.default.removeItem(at: $0) } }
        var run = BackupRun(folder: nas, queue: queue, isDefaultFolder: false)
        run.lock = queue.appendingPathComponent("cairn.lock")
        run.connect = { folder in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) // "mounted"
            return .connected("smb://nas.example/Home")
        }
        let r = try run.run(manifest(), excluded: [], trigger: .auto, at: Samples.date)
        guard case .saved = r.outcome else { Issue.record("expected saved, got \(r.outcome)"); return }
        #expect(r.connected == .connected("smb://nas.example/Home"))
    }

    @Test func backupQueuesWhenTheNASDoesntAnswer() throws {
        let nas = tempDir("nas"), queue = tempDir("queue")
        defer { [nas, queue].forEach { try? FileManager.default.removeItem(at: $0) } }
        var run = BackupRun(folder: nas, queue: queue, isDefaultFolder: false)
        run.lock = queue.appendingPathComponent("cairn.lock")
        run.connect = { _ in .unreachable("smb://nas.example/Home") }
        let r = try run.run(manifest(), excluded: [], trigger: .auto, at: Samples.date)
        guard case .queued = r.outcome else { Issue.record("expected queued, got \(r.outcome)"); return }
        #expect(r.connected == .unreachable("smb://nas.example/Home"))
    }
}

@Suite struct MissingBackupFolderTests {
    @Test func findsFoldersASyncAppRenamed() throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent("cairn-lookalike-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: parent) }
        for name in ["Cairn_2026-12-6_conflict (1)", "Cairn 2", "Cairnstuff", "Cairn2", "cairn-revert", "Other"] {
            try fm.createDirectory(at: parent.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        fm.createFile(atPath: parent.appendingPathComponent("Cairn.txt").path, contents: Data())
        let found = NASAutoMount.lookAlikes(of: parent.appendingPathComponent("Cairn"))
        #expect(found == ["Cairn 2", "Cairn_2026-12-6_conflict (1)"])
    }

    @Test func saysTheFolderIsMissingNotTheShare() {
        let folder = URL(fileURLWithPath: "/Volumes/Home/Backups/Cairn")
        let plain = NASAutoMount.missingFolderMessage(share: "smb://nas.example/Home", folder: folder, lookAlikes: [])
        #expect(plain == "smb://nas.example/Home is connected, but /Volumes/Home/Backups/Cairn isn't there. It may have been renamed or moved.")
        let long = "Cairn" + String(repeating: "_2026-12-6_conflict (1)", count: 5)
        let hinted = NASAutoMount.missingFolderMessage(share: "smb://nas.example/Home", folder: folder, lookAlikes: [long, "Cairn 2"])
        #expect(hinted.contains("perhaps by a sync app: found \"\(long.prefix(60))…\" and 1 more next to it."))
        #expect(hinted.hasSuffix("Rename it back to Cairn, or choose the new folder in Settings."))
    }
}
