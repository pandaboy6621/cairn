import Adwaita
import CAdw
import CairnCore
import Foundation

/// The vault window's state: set a password, unlock, change it, or show the
/// recovery key once. The unlocked key lives only in memory for this run of
/// the app (unless the user chooses to remember it in the login keyring).
struct VaultState {
    enum Step: Equatable {
        case create, unlock, change
        /// Shown once after creating; dropped when the window closes.
        case recovery(String)
    }

    var step: Step?
    var key: VaultKey?
    /// The backup folder has a vault.
    var exists = false
    /// This computer remembers the current vault's key.
    var isRemembered = false
    /// Refs with a secret saved in this computer's secrets file.
    var captured: Set<String> = []
    /// Refs to save once the user unlocks.
    var pendingCapture: [String]?
    var capturing = false

    var password = ""
    var confirm = ""
    var newPassword = ""
    var useRecoveryKey = false
    var remember = false
    var savedRecoveryKey = false
    var working = false
    var error: String?

    mutating func clearFields() {
        password = ""
        confirm = ""
        newPassword = ""
        useRecoveryKey = false
        savedRecoveryKey = false
        remember = false
        error = nil
    }

    var title: String {
        switch step {
        case .create: return "Set a Vault Password"
        case .unlock: return "Unlock Sensitive Items"
        case .change: return "Change Vault Password"
        case .recovery: return "Save Your Recovery Key"
        case nil: return ""
        }
    }
}

struct VaultActions {
    var create: () -> Void
    var unlock: () -> Void
    var change: () -> Void
    var close: () -> Void
    var copyRecoveryKey: () -> Void
}

/// The vault window's content for each step.
struct VaultPage: View {
    @Binding var state: VaultState
    var folder: URL
    var actions: VaultActions

    var view: Body {
        ScrollView {
            VStack(spacing: 18) {
                header
                switch state.step {
                case .create: createForm
                case .unlock: unlockForm
                case .change: changeForm
                case .recovery(let key): recovery(key)
                case nil: Text("")
                }
            }
            .padding(24)
        }
        .hscrollbarPolicy(.never)
        .vexpand()
    }

    var header: AnyView {
        HStack(spacing: 14) {
            Symbol(icon: .custom(name: "channel-secure-symbolic"))
                .pixelSize(20)
                .style("tile")
                .style("tile-lg")
                .style("tint-orange")
                .valign(.start)
            Text(detail)
                .wrap()
                .halign(.start)
                .hexpand()
        }
    }

    var detail: String {
        let where_ = BackupFolder.displayPath(folder)
        switch state.step {
        case .create:
            return "Wi-Fi passwords, SSH keys and access tokens are encrypted with this password before they're saved. Every computer that backs up to \(where_) uses the same one."
        case .unlock:
            return state.useRecoveryKey ? "Enter the recovery key you saved when the vault was created."
                                        : "Enter the vault password for \(where_)."
        case .change:
            return "Your saved secrets stay as they are, and your recovery key keeps working. Other computers using \(where_) will need the new password."
        case .recovery:
            return "This is the only way back in if you forget the password. Cairn shows it once and never stores it. Keep it in a password manager or on paper."
        case nil:
            return ""
        }
    }

    /// The login keyring is reached through `secret-tool` (libsecret-tools).
    static var keyringAvailable: Bool { FileManager.default.isExecutableFile(atPath: "/usr/bin/secret-tool") }

    var rememberRow: AnyView {
        SwitchRow("Remember on this computer", isOn: $state.remember)
            .subtitle(Self.keyringAvailable
                      ? "Keeps the vault key in your login keyring, so Cairn doesn't ask again here."
                      : "Needs the libsecret-tools package (sudo apt install libsecret-tools).")
            .insensitive(!Self.keyringAvailable)
    }

    var createForm: AnyView {
        VStack(spacing: 18) {
            Form {
                PasswordEntryRow("Password (at least 8 characters)", text: $state.password)
                PasswordEntryRow("Repeat password", text: $state.confirm)
                    .onSubmit { actions.create() }
                rememberRow
            }
            footer("Create Vault", enabled: VaultText.newPasswordProblem(state.password, confirm: state.confirm) == nil,
                   hint: state.password.isEmpty ? nil : VaultText.newPasswordProblem(state.password, confirm: state.confirm),
                   perform: actions.create)
        }
    }

    var unlockForm: AnyView {
        VStack(spacing: 18) {
            Form {
                if state.useRecoveryKey {
                    EntryRow("Recovery key", text: $state.password)
                        .onSubmit { actions.unlock() }
                } else {
                    PasswordEntryRow("Password", text: $state.password)
                        .onSubmit { actions.unlock() }
                }
                SwitchRow("Use my recovery key instead", isOn: $state.useRecoveryKey)
                rememberRow
            }
            footer("Unlock", enabled: !state.password.isEmpty, hint: nil, perform: actions.unlock)
        }
    }

    var changeForm: AnyView {
        VStack(spacing: 18) {
            Form {
                if state.key == nil {
                    PasswordEntryRow("Current password", text: $state.password)
                }
                PasswordEntryRow("New password (at least 8 characters)", text: $state.newPassword)
                PasswordEntryRow("Repeat new password", text: $state.confirm)
                    .onSubmit { actions.change() }
            }
            footer("Change Password",
                   enabled: (state.key != nil || !state.password.isEmpty)
                       && VaultText.newPasswordProblem(state.newPassword, confirm: state.confirm) == nil,
                   hint: state.newPassword.isEmpty ? nil : VaultText.newPasswordProblem(state.newPassword, confirm: state.confirm),
                   perform: actions.change)
        }
    }

    func recovery(_ key: String) -> AnyView {
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                Text(key)
                    .wrap()
                    .inspect { storage, _ in
                        if let label = storage.opaquePointer {
                            gtk_label_set_selectable(label, 1)
                            gtk_widget_set_focusable(UnsafeMutablePointer<GtkWidget>(label), 0) // else GTK selects it all on opening
                        }
                    }
                    .monospace()
                    .title2()
                    .halign(.start)
                    .hexpand()
                Button("Copy") { actions.copyRecoveryKey() }
                    .valign(.center)
            }
            .padding(14)
            .card()
            Form {
                SwitchRow("I've saved my recovery key", isOn: $state.savedRecoveryKey)
            }
            HStack {
                Text("").hexpand()
                Button("Done") { actions.close() }
                    .suggested()
                    .pill()
                    .insensitive(!state.savedRecoveryKey)
            }
        }
    }

    func footer(_ action: String, enabled: Bool, hint: String?, perform: @escaping () -> Void) -> AnyView {
        HStack(spacing: 12) {
            Spinner()
                .visible(state.working)
            Text(state.error ?? hint ?? "")
                .wrap()
                .halign(.start)
                .hexpand()
                .style(state.error == nil ? "dim-label" : "error")
            Button("Cancel") { actions.close() }
            Button(action) { perform() }
                .suggested()
                .insensitive(!enabled || state.working)
        }
        .insensitive(state.working)
    }
}

/// Puts text on the clipboard (the recovery key's Copy button).
enum Clipboard {
    @MainActor static func set(_ text: String) {
        guard let display = gdk_display_get_default(), let clipboard = gdk_display_get_clipboard(display) else { return }
        gdk_clipboard_set_text(clipboard, text)
    }
}
