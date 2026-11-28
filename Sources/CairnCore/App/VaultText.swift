import Foundation

/// The words in the Linux app's vault window and Sensitive page (the Mac's are
/// the same, with "Mac" for "computer"), shared and tested.
public enum VaultText {
    public static let minimumPassword = 8

    /// Why the Create (or Change) button can't go yet, or nil when it can.
    public static func newPasswordProblem(_ password: String, confirm: String) -> String? {
        if password.count < minimumPassword { return "Use at least \(minimumPassword) characters." }
        if confirm.isEmpty { return "Type the password again to confirm it." }
        if password != confirm { return "The passwords don't match." }
        return nil
    }

    /// "3 of 5 secrets saved".
    public static func savedCount(saved: Int, total: Int) -> String {
        "\(saved) of \(total) secret\(total == 1 ? "" : "s") saved"
    }

    /// The Save button: "Save 2 Secrets…", or "Save…" when nothing new is checked.
    public static func saveButton(_ count: Int) -> String {
        count == 0 ? "Save…" : "Save \(count) Secret\(count == 1 ? "" : "s")…"
    }

    /// After saving secrets.
    public static func describe(_ r: SecretCapture.Report) -> String {
        var parts = ["Saved \(r.saved.count) secret\(r.saved.count == 1 ? "" : "s")"]
        if !r.unchanged.isEmpty { parts.append("\(r.unchanged.count) unchanged") }
        if !r.missing.isEmpty { parts.append("\(r.missing.count) with nothing to save") }
        if !r.failed.isEmpty { parts.append("\(r.failed.count) failed") }
        return parts.joined(separator: ", ") + (r.stoppedEarly ? ". Stopped when a password prompt was cancelled." : ".")
    }

    /// The Sensitive page's notice while it's locked.
    public static func lockedNotice(hasVault: Bool) -> String {
        hasVault
            ? "Wi-Fi passwords, SSH keys and access tokens are encrypted with your vault password. Unlock to choose which ones to back up."
            : "Wi-Fi passwords, SSH keys and access tokens are only ever stored encrypted with a password. Set one to include them in backups."
    }

    /// The sensitive items worth saving: checked, not saved yet, and with a secret to save
    /// (VPN configurations are names only).
    public static func refsToSave(_ list: Checklist, captured: Set<String>) -> [String] {
        list.items(in: .sensitive)
            .filter { $0.isChecked && $0.group != "VPN configurations" && !captured.contains(Checklist.ref(sensitiveID: $0.id)) }
            .map { Checklist.ref(sensitiveID: $0.id) }
    }

    /// Unchecked items the backup leaves out. A sensitive item whose secret was never
    /// saved isn't a choice the user made yet, so it isn't recorded as left out.
    public static func excluded(_ list: Checklist, captured: Set<String>) -> [String] {
        list.items.filter { !$0.isChecked && ($0.category != .sensitive || captured.contains(Checklist.ref(sensitiveID: $0.id))) }
            .map(\.id).sorted()
    }
}
