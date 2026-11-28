import Foundation
import Testing
@testable import CairnCore

/// The Linux vault window's words and rules. Made-up network and key names.
@Suite struct VaultTextTests {
    @Test func newPasswordRules() {
        #expect(VaultText.newPasswordProblem("short", confirm: "short") == "Use at least 8 characters.")
        #expect(VaultText.newPasswordProblem("long enough", confirm: "") == "Type the password again to confirm it.")
        #expect(VaultText.newPasswordProblem("long enough", confirm: "long enougH") == "The passwords don't match.")
        #expect(VaultText.newPasswordProblem("long enough", confirm: "long enough") == nil)
    }

    @Test func words() {
        #expect(VaultText.savedCount(saved: 1, total: 3) == "1 of 3 secrets saved")
        #expect(VaultText.saveButton(0) == "Save…" && VaultText.saveButton(1) == "Save 1 Secret…" && VaultText.saveButton(2) == "Save 2 Secrets…")
        var r = SecretCapture.Report()
        r.saved = ["wifi/Example Home"]
        r.missing = ["token/gh"]
        #expect(VaultText.describe(r) == "Saved 1 secret, 1 with nothing to save.")
        #expect(VaultText.lockedNotice(hasVault: false).hasSuffix("Set one to include them in backups."))
    }

    static func list() -> Checklist {
        var m = Manifest(device: Device(name: "test-laptop", os: "linux", osVersion: "26.04"), created: Date(timeIntervalSince1970: 0))
        m.sensitive = [SensitiveRef(type: "wifi", ref: "vault://wifi/Example Home"),
                       SensitiveRef(type: "wifi", ref: "vault://wifi/Example Cafe")]
        m.packages = [PackageItem(id: "htop", kind: .apt, resolvers: ["apt": "htop"])]
        var list = Checklist(manifest: m)
        list.setSensitiveUnlocked(true)
        return list
    }

    @Test func whatToSaveAndWhatToLeaveOut() throws {
        var list = Self.list()
        let ids = list.items(in: .sensitive).map(\.id)
        #expect(ids.count == 2)
        let home = Checklist.ref(sensitiveID: ids[0]), cafe = Checklist.ref(sensitiveID: ids[1])
        list.setChecked(ids[0], true)
        list.setChecked(ids[1], true)
        // Both checked, one saved already: only the other needs saving.
        #expect(VaultText.refsToSave(list, captured: [home]) == [cafe])
        // Unchecked and never saved isn't a choice yet; unchecked after saving is.
        list.setChecked(ids[0], false)
        list.setChecked(ids[1], false)
        let htop = try #require(list.items.first { $0.category != .sensitive }).id
        list.setChecked(htop, false)
        let left = VaultText.excluded(list, captured: [home])
        #expect(left.contains(ids[0]) && !left.contains(ids[1]))
        #expect(left.contains(htop))
    }
}
