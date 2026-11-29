import Foundation
import Testing
@testable import CairnCore

/// Removing old snapshots: only this computer's, never the newest three, and font
/// copies only when nothing uses them. Snapshots here are made-up manifests.
@Suite struct SnapshotRetentionTests {
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cairn-retention-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `count` snapshots for `device`, an hour apart, each one different.
    static func fill(_ store: SnapshotStore, device: String, count: Int, fonts: [FontItem] = []) throws {
        for i in 0..<count {
            var m = Samples.manifest
            m.device.name = device
            m.packages.append(PackageItem(id: "tool\(i)", kind: .formula, resolvers: ["brew": "tool\(i)"]))
            m.fonts = fonts
            _ = try store.save(m, excluded: [], trigger: .auto, at: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 3600))
        }
    }

    @Test func offByDefault() throws {
        let store = SnapshotStore(root: try Self.folder())
        try Self.fill(store, device: "mac", count: 6)
        let report = try SnapshotRetention.prune(store, device: "mac", policy: .off, apply: true)
        #expect(report.isEmpty)
        #expect(store.list(device: "mac").count == 6)
        #expect(SnapshotRetention.Policy(keep: 0, maxBytes: 0).isOff)
    }

    @Test func keepsTheNewestByCount() throws {
        let store = SnapshotStore(root: try Self.folder())
        try Self.fill(store, device: "mac", count: 8)
        let before = store.list(device: "mac")
        let dry = try SnapshotRetention.prune(store, device: "mac", policy: .init(keep: 5), apply: false)
        #expect(dry.removed.map(\.id) == before.suffix(3).reversed().map(\.id)) // oldest first
        #expect(store.list(device: "mac").count == 8) // a dry run removes nothing
        let report = try SnapshotRetention.prune(store, device: "mac", policy: .init(keep: 5), apply: true)
        #expect(report.removed.count == 3)
        #expect(report.freedBytes > 0)
        #expect(store.list(device: "mac").map(\.id) == Array(before.prefix(5)).map(\.id))
    }

    @Test func neverFewerThanThree() throws {
        let store = SnapshotStore(root: try Self.folder())
        try Self.fill(store, device: "mac", count: 5)
        try SnapshotRetention.prune(store, device: "mac", policy: .init(keep: 1), apply: true)
        #expect(store.list(device: "mac").count == SnapshotRetention.minimumKept)
        try SnapshotRetention.prune(store, device: "mac", policy: .init(maxBytes: 1), apply: true)
        #expect(store.list(device: "mac").count == SnapshotRetention.minimumKept)
    }

    @Test func keepsUnderTheSizeLimit() throws {
        let store = SnapshotStore(root: try Self.folder())
        try Self.fill(store, device: "mac", count: 8)
        let all = store.list(device: "mac")
        let fiveWorth = all.prefix(5).map(SnapshotRetention.size(of:)).reduce(0, +)
        try SnapshotRetention.prune(store, device: "mac", policy: .init(maxBytes: fiveWorth), apply: true)
        #expect(store.list(device: "mac").map(\.id) == Array(all.prefix(5)).map(\.id))
    }

    @Test func leavesOtherComputersAlone() throws {
        let store = SnapshotStore(root: try Self.folder())
        try Self.fill(store, device: "mac", count: 6)
        try Self.fill(store, device: "laptop", count: 6)
        try SnapshotRetention.prune(store, device: "mac", policy: .init(keep: 3), apply: true)
        #expect(store.list(device: "mac").count == 3)
        #expect(store.list(device: "laptop").count == 6)
    }

    @Test func removesOnlyFontsNothingUsesOnceTheyreOld() throws {
        let root = try Self.folder()
        let store = SnapshotStore(root: root)
        let fonts = FontStore.folder(in: root)
        try FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: true)
        let kept = FontItem(file: "Kept.ttf", name: "Kept", sha256: String(repeating: "a", count: 64), size: 4)
        let dropped = FontItem(file: "Old.ttf", name: "Old", sha256: String(repeating: "b", count: 64), size: 4)
        let fresh = FontItem(file: "New.ttf", name: "New", sha256: String(repeating: "c", count: 64), size: 4)
        for f in [kept, dropped, fresh] { try Data("font".utf8).write(to: fonts.appendingPathComponent(f.storedName)) }
        // The old snapshots used `dropped`; the newest three use `kept`; nothing uses `fresh` yet.
        for i in 0..<3 {
            var m = Samples.manifest
            m.device.name = "mac"; m.fonts = [dropped]
            m.packages.append(PackageItem(id: "old\(i)", kind: .formula, resolvers: ["brew": "old\(i)"]))
            _ = try store.save(m, excluded: [], trigger: .auto, at: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
        }
        try Self.fill(store, device: "mac", count: 3, fonts: [kept])
        let now = Date()
        let old = now.addingTimeInterval(-2 * 24 * 3600)
        for f in [kept, dropped] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: fonts.appendingPathComponent(f.storedName).path)
        }
        let report = try SnapshotRetention.prune(store, device: "mac", policy: .init(keep: 3), apply: true, now: now)
        #expect(report.removed.count == 3)
        #expect(report.removedFonts == [dropped.storedName])
        let left = try FileManager.default.contentsOfDirectory(atPath: fonts.path).sorted()
        #expect(left == [kept.storedName, fresh.storedName].sorted())
    }

    @Test func aBackupCleansUpAfterSaving() throws {
        let root = try Self.folder()
        let queue = try Self.folder()
        var run = BackupRun(folder: root, queue: queue, isDefaultFolder: false, retention: .init(keep: 4))
        run.lock = root.appendingPathComponent(".lock")
        var last = BackupRun.Result(outcome: .unchanged(Snapshot(info: .init(id: "x", device: "mac", created: Date(), parent: nil, trigger: .auto, summary: "", excluded: []), url: root)))
        for i in 0..<6 {
            var m = Samples.manifest
            m.device.name = "mac"
            m.packages.append(PackageItem(id: "tool\(i)", kind: .formula, resolvers: ["brew": "tool\(i)"]))
            last = try run.run(m, excluded: [], trigger: .auto, at: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 60))
        }
        #expect(run.store.list(device: "mac").count == 4)
        #expect(last.pruned.removed.count == 1)
    }
}
