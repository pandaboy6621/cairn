import Foundation
import Testing
@testable import CairnCore

/// Cairn's Linux notifications: the exact gdbus call, and what each one says. Made-up snapshots.
@Suite struct DesktopNotificationTests {
    @Test func oneNarrowGdbusCall() {
        let n = DesktopNotification(id: "backup", title: "It's \"done\"", body: "back\\slash")
        let c = n.command
        #expect(c.program == "gdbus")
        #expect(c.arguments.last == #"{'title': <'It\'s "done"'>, 'body': <'back\\slash'>}"#)
        #expect(CommandPolicy.notifications.allows(c))
        #expect(!CommandPolicy.notifications.allows(Command("gdbus", ["call", "--session", "--dest", "org.freedesktop.systemd1"])))
        var other = c
        other.arguments[8] = "org.example.Other" // someone else's app id
        #expect(!CommandPolicy.notifications.allows(other))
        #expect(!CommandPolicy.readOnly.allows(c))
    }

    @Test func whatTheySay() throws {
        let folder = URL(fileURLWithPath: "/mnt/nas/Cairn")
        let snapshot = Snapshot(info: SnapshotInfo(id: "2026-11-28-100000", device: "test-laptop", created: Date(timeIntervalSince1970: 0),
                                                   parent: "2026-11-27-100000", trigger: .auto, summary: "+3 -1 ~0", excluded: []),
                                url: folder.appendingPathComponent("x"))
        #expect(DesktopNotification.backup(.saved(snapshot), folder: folder)?.body == "Changes since the last backup: 3 added, 1 removed.")
        #expect(DesktopNotification.backup(.unchanged(snapshot), folder: folder) == nil)
        var first = snapshot
        first.info.summary = "first snapshot"
        first.info.parent = nil
        #expect(DesktopNotification.backup(.saved(first), folder: folder)?.body == "The first backup of this computer is in /mnt/nas/Cairn.")
        #expect(DesktopNotification.backup(.queued(snapshot), folder: folder)?.body.contains("isn't reachable") == true)
        #expect(DesktopNotification.syncWaiting(0) == nil)
        #expect(DesktopNotification.syncWaiting(2)?.body == "2 changes to review. Open Cairn and choose Sync to see them.")
        #expect(DesktopNotification.updateAvailable("0.4.0").title == "Cairn 0.4.0 is available")
    }

    @Test func updateNotifiedOncePerVersion() throws {
        let defaults = UserDefaults(suiteName: "cairn-tests-\(UUID().uuidString)")
        let page = URL(string: "https://github.com/pandaboy6621/cairn/releases")!
        let u = Updates.Update(version: Updates.Version("0.4.0")!, archive: page, checksum: page, size: 1, page: page, notes: "")
        #expect(LinuxUpdates.shouldNotify(u, defaults: defaults))
        LinuxUpdates.recordNotified(u, defaults: defaults)
        #expect(!LinuxUpdates.shouldNotify(u, defaults: defaults))
    }
}
