import Foundation
import Testing
@testable import CairnCore

/// Automatic backups must not save a snapshot, or lose anything, just because the NAS
/// wasn't mounted, the Mac was undocked, or macOS had nothing to say yet.
@Suite struct SteadyBackupTests {
    private func tempDir(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("cairn-\(name)-\(UUID().uuidString)", isDirectory: true)
    }
    private let wifi = SensitiveRef(type: "wifi", ref: "vault://wifi/ExampleNet", include: true)
    private func display(_ id: String, main: Bool = false) -> DisplayItem {
        DisplayItem(id: id, name: id, builtin: id == "builtin", main: main, x: 0, y: 0, width: 1920, height: 1080)
    }
    private func manifest() -> Manifest {
        Manifest(device: Device(name: "test-mac", os: "macos", osVersion: "14.5"), created: Samples.date,
                 packages: [PackageItem(id: "git", kind: .formula, resolvers: ["brew": "git"])],
                 shares: [ShareItem(url: "smb://nas.example/Home", username: "alex", favorite: false)])
    }

    @Test func keepsWiFiWhenMacOSListsNone() {
        var before = manifest(); before.sensitive = [wifi]
        #expect(BackupRun.keepingUnseen(manifest(), from: before).sensitive == [wifi])
        // Forgetting one of several is a real change.
        var two = before; two.sensitive.append(SensitiveRef(type: "wifi", ref: "vault://wifi/Other", include: true))
        #expect(BackupRun.keepingUnseen(before, from: two).sensitive == [wifi])
    }

    @Test func undockingKeepsTheMonitorArrangement() {
        var docked = manifest()
        docked.layout.displays = DisplayLayout(displays: [display("m-1", main: true), display("m-2")])
        docked.layout.wallpaper = WallpaperLayout(pictures: [DesktopPicture(display: "m-1", path: "/a.heic")])
        var undocked = manifest()
        undocked.layout.displays = DisplayLayout(displays: [display("builtin", main: true)])
        undocked.layout.wallpaper = WallpaperLayout(pictures: [DesktopPicture(display: "builtin", path: "/a.heic")])
        let kept = BackupRun.keepingUnseen(undocked, from: docked)
        #expect(kept.layout == docked.layout)
        // Docking again takes what's there.
        #expect(BackupRun.keepingUnseen(docked, from: undocked) == docked)
    }

    @Test func sharesOnlyVanishWhenOnline() {
        var away = manifest(); away.shares = []
        #expect(BackupRun.keepingUnseen(away, from: manifest(), offline: true).shares == manifest().shares)
        #expect(BackupRun.keepingUnseen(away, from: manifest()).shares.isEmpty)
    }

    @Test func offlineRunsRememberTheSelectionAndSecrets() throws {
        let nas = tempDir("nas"), away = tempDir("away"), queue = tempDir("queue")
        defer { [nas, away, queue].forEach { try? FileManager.default.removeItem(at: $0) } }
        let fm = FileManager.default
        try fm.createDirectory(at: nas, withIntermediateDirectories: true)
        let secret = SecretsFile(secrets: [wifi.ref: SealedData(nonce: Data([1]), ciphertext: Data([2]), tag: Data([3]))])
        try fm.createDirectory(at: VaultStore.secretsURL(in: nas, device: "test-mac").deletingLastPathComponent(), withIntermediateDirectories: true)
        try secret.write(to: VaultStore.secretsURL(in: nas, device: "test-mac"))
        var run = BackupRun(folder: nas, queue: queue, isDefaultFolder: false, retention: .init())
        run.lock = queue.appendingPathComponent("cairn.lock")
        run.connect = { _ in .nothingToDo }
        var full = manifest(); full.sensitive = [wifi]
        _ = try run.run(full, excluded: ["package:formula:vlc"], trigger: .auto, at: Samples.date)
        #expect(run.store.list().count == 1)

        // The NAS goes away: the last selection is still known, and nothing sensitive can be read.
        try fm.moveItem(at: nas, to: away)
        #expect(run.previousExclusions(device: "test-mac") == ["package:formula:vlc"])
        #expect(run.previousManifest(device: "test-mac")?.sensitive == [wifi])
        let r = try run.run(manifest(), excluded: run.previousExclusions(device: "test-mac"), trigger: .auto, at: Samples.date + 60)
        guard case .queued = r.outcome else { Issue.record("expected queued"); return }

        // Back again: the queued one matches, so history gains nothing.
        try fm.moveItem(at: away, to: nas)
        let back = try run.run(full, excluded: ["package:formula:vlc"], trigger: .auto, at: Samples.date + 120)
        guard case .unchanged = back.outcome else { Issue.record("expected unchanged, got \(back.outcome)"); return }
        #expect(back.flushed.isEmpty && run.store.list().count == 1 && run.queueStore.list().isEmpty)
    }

    @Test func connectsOnceBeforeAnythingIsRead() {
        let nas = tempDir("nas"), queue = tempDir("queue")
        defer { [nas, queue].forEach { try? FileManager.default.removeItem(at: $0) } }
        var run = BackupRun(folder: nas, queue: queue, isDefaultFolder: false)
        run.connect = { try? FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true); return .connected("smb://nas.example/Home") }
        run.connectFirst()
        #expect(run.folderIsAvailable())
        try? FileManager.default.removeItem(at: nas)
        #expect(run.connect(nas) == .connected("smb://nas.example/Home") && !run.folderIsAvailable())
    }

    @Test func defaultAppsIgnoreRegistrationDates() {
        func entry(_ scheme: String, _ date: Int) -> SettingValue {
            .dict(["LSHandlerURLScheme": .string(scheme), "LSHandlerRoleAll": .string("com.example.app"), "LSHandlerModificationDate": .int(date)])
        }
        let a = DefaultAppHandler.stable(.array([entry("music", 1), entry("mailto", 2)]))
        #expect(a == DefaultAppHandler.stable(.array([entry("mailto", 9), entry("music", 8)])))
        #expect(DefaultAppHandler.parse(a).map(\.target) == ["mailto", "music"])
    }
}

@Suite struct NoticeTests {
    @Test func sandboxedAppsAreANoteNotAWarning() {
        let n = ScanNotices.explain(["defaults: skipped sandboxed apps (macOS protects their data): com.apple.TextEdit"])
        #expect(n.count == 1 && n[0].level == .note)
        #expect(n[0].title == "TextEdit’s settings aren’t backed up")
        #expect(Notice.summary(n) == "1 note")
    }

    @Test func realProblemsComeFirst() {
        let n = ScanNotices.explain([".zshrc: left out 2 lines that looked like a secret", "brew: skipped: it broke: badly", "something new"])
        #expect(n.map(\.level) == [.warning, .warning, .note])
        #expect(n[0].title == "Couldn’t scan Homebrew" && n[0].detail.hasSuffix("it broke: badly"))
        #expect(n[1].detail == "something new")
        #expect(Notice.summary(n) == "2 need attention" && Notice.summary([]) == nil)
    }

    @Test func healthSpeaksUpWhenBackupsAreStuck() {
        var h = BackupHealth(folder: URL(fileURLWithPath: "/Volumes/Home/Cairn"), isDefaultFolder: false, available: false)
        h.automatic = true
        h.waiting = 64
        h.waitingSince = Samples.date
        #expect(h.notices(now: Samples.date + 3600).map(\.level) == [.note])
        #expect(h.notices(now: Samples.date + 2 * 86_400).first?.level == .warning)
        #expect(h.notices(now: Samples.date + 3600)[0].detail.contains("64 backups are waiting"))
        h.lookAlikes = ["Cairn_conflict (1)"]
        #expect(h.notices(now: Samples.date + 60).first?.id == "folder-renamed")
        h.available = true; h.waiting = 0; h.lastBackup = Samples.date
        #expect(h.notices(now: Samples.date + 90 * 86_400).isEmpty) // automatic, nothing changed
        h.toolMissing = true
        #expect(h.notices().map(\.id) == ["tool-missing"])
        h.automatic = false
        #expect(h.notices(now: Samples.date + 20 * 86_400).map(\.id) == ["stale"])
    }
}

@Suite struct HistoryTextTests {
    @Test func namesThingsInPlainWords() {
        #expect(HistoryText.label("cask:vlc", in: "packages") == "vlc")
        #expect(HistoryText.label("497799835 Xcode", in: "apps") == "Xcode")
        #expect(HistoryText.label("/Applications/Safari.app", in: "layout.dock") == "Safari")
        #expect(HistoryText.label("vault://wifi/ExampleNet", in: "sensitive") == "ExampleNet (Wi-Fi)")
        #expect(HistoryText.label("dock.autohide", in: "settings") == "Hide the dock automatically")
        #expect(HistoryText.change(.init(id: "dock.autohide", from: "true", to: "false"), in: "settings").detail == "On → Off")
        #expect(HistoryText.change(.init(id: "x", from: "[159 items]", to: "[159 items]"), in: "settings").detail == nil)
    }

    @Test func readsStoredSummaries() {
        #expect(HistoryText.summary("first snapshot") == "First snapshot")
        #expect(HistoryText.summary("+3 -0 ~2") == "3 added, 2 changed")
        #expect(HistoryText.summary("+0 -112 ~1 ~111 secrets") == "112 removed, 1 changed, 111 secrets updated")
    }
}
