import CairnCore
import Foundation

/// The vault's work, like the Mac's VaultFlow: create, unlock, change the
/// password, remember or forget the key in the login keyring, and save secrets
/// (read with SecretReader, encrypted with the vault key). PBKDF2 at 600,000
/// iterations takes a moment, so it runs off the main loop.
extension MainView {
    nonisolated static var vaultCache: VaultKeyCache { PlatformVaultKeyCache.make() }

    var vaultActions: VaultActions {
        VaultActions(create: { onMainLoop { createVault() } },
                     unlock: { onMainLoop { unlockVault() } },
                     change: { onMainLoop { changeVaultPassword() } },
                     close: { onMainLoop { closeVault() } },
                     copyRecoveryKey: {
                         if case .recovery(let key) = vault.step {
                             Clipboard.set(key)
                             toastText = "Recovery key copied"
                             toast.signal()
                         }
                     })
    }

    /// Opens the right window for the backup folder: set a password, or unlock.
    func openVault() {
        vault.clearFields()
        vault.step = VaultStore.exists(in: folder) ? .unlock : .create
    }

    func openChangeVaultPassword() {
        vault.clearFields()
        vault.step = .change
    }

    func closeVault() {
        if case .recovery = vault.step {} else { vault.pendingCapture = nil }
        vault.step = nil
        vault.clearFields()
    }

    /// After a scan or a folder change: is there a vault, is its key remembered,
    /// and which secrets are saved. Unlocks the Sensitive page when a vault exists.
    func refreshVault(device: String) {
        let folder = folder
        let exists = VaultStore.exists(in: folder)
        var remembered: VaultKey?
        if let envelope = try? VaultStore.read(in: folder) { remembered = Vault.cachedKey(for: envelope, cache: Self.vaultCache) }
        if vault.exists != exists || !exists { vault.key = nil }
        vault.exists = exists
        vault.isRemembered = remembered != nil
        if let remembered { vault.key = remembered }
        vault.captured = Set(VaultStore.readSecrets(in: folder, device: device).secrets.keys)
        checklist?.setSensitiveUnlocked(exists)
        checklist?.checkCaptured(vault.captured)
    }

    func createVault() {
        guard VaultText.newPasswordProblem(vault.password, confirm: vault.confirm) == nil else { return }
        let folder = folder, password = vault.password
        runVault {
            let made = try Vault.create(password: password)
            try VaultStore.write(made.envelope, in: folder)
            return (made.key, made.recoveryKey, made.envelope.id)
        }
    }

    func unlockVault() {
        let folder = folder, secret = vault.password, recovery = vault.useRecoveryKey
        runVault {
            let envelope = try VaultStore.read(in: folder)
            let key = recovery ? try Vault.unlock(envelope, recoveryKey: secret) : try Vault.unlock(envelope, password: secret)
            return (key, nil, envelope.id)
        }
    }

    func changeVaultPassword() {
        guard VaultText.newPasswordProblem(vault.newPassword, confirm: vault.confirm) == nil else { return }
        let folder = folder, current = vault.password, new = vault.newPassword, known = vault.key
        runVault {
            let envelope = try VaultStore.read(in: folder)
            let key = try known ?? Vault.unlock(envelope, password: current)
            let changed = try Vault.changePassword(envelope, key: key, newPassword: new)
            try VaultStore.write(changed, in: folder, replacing: true)
            return (key, nil, changed.id)
        }
    }

    /// Drops the key from memory. A key remembered in the keyring stays there
    /// (Forget removes it), so it unlocks again on the next start.
    func lockVault() {
        vault.key = nil
        toastText = vault.isRemembered ? "Locked until Cairn starts again" : "Locked"
        toast.signal()
    }

    /// Keep the unlocked key in the login keyring from now on.
    func rememberVaultKey() {
        guard let key = vault.key, let envelope = try? VaultStore.read(in: folder) else { return }
        do {
            try Self.vaultCache.save(key, vaultID: envelope.id)
            vault.isRemembered = true
            toastText = "This computer will remember the vault password"
        } catch {
            toastText = "Couldn't remember the password on this computer: \(error.localizedDescription)"
        }
        toast.signal()
    }

    /// Stop remembering the key on this computer, and lock.
    func forgetVaultKey() {
        if let envelope = try? VaultStore.read(in: folder) { Self.vaultCache.remove(vaultID: envelope.id) }
        vault.isRemembered = false
        vault.key = nil
        toastText = "This computer no longer remembers the vault password"
        toast.signal()
    }

    private func runVault(_ work: @escaping @Sendable () throws -> (VaultKey, String?, String)) {
        vault.working = true
        vault.error = nil
        let remember = vault.remember
        let changing = vault.step == .change
        let device = checklist?.source.device.name
        Task.detached {
            let result = Result { try work() }
            var rememberProblem: String?
            if case .success(let (key, _, vaultID)) = result, remember {
                do { try Self.vaultCache.save(key, vaultID: vaultID) } catch { rememberProblem = error.localizedDescription }
            }
            onMainLoop {
                vault.working = false
                switch result {
                case .failure(let e):
                    vault.error = e.localizedDescription
                    vault.password = ""
                    vault.confirm = ""
                    vault.newPassword = ""
                case .success(let (key, recovery, _)):
                    vault.key = key
                    vault.exists = true
                    if remember && rememberProblem == nil { vault.isRemembered = true }
                    if let device { refreshVault(device: device) }
                    vault.key = key
                    vault.clearFields()
                    vault.step = recovery.map { .recovery($0) }
                    if let rememberProblem {
                        toastText = "Couldn't remember the password on this computer: \(rememberProblem)"
                        toast.signal()
                    } else if changing {
                        toastText = "Vault password changed"
                        toast.signal()
                    } else if remember {
                        toastText = "This computer will remember the vault password"
                        toast.signal()
                    }
                    if let refs = vault.pendingCapture {
                        vault.pendingCapture = nil
                        saveSecrets(refs)
                    }
                }
            }
        }
    }

    /// Reads these secrets (Wi-Fi passwords from NetworkManager, key and token
    /// files) and saves them encrypted. Unlocks first if needed.
    func saveSecrets(_ refs: [String]) {
        guard !refs.isEmpty, !vault.capturing else { return }
        guard let key = vault.key else {
            vault.pendingCapture = refs
            vault.clearFields()
            vault.step = .unlock
            return
        }
        guard let device = checklist?.source.device.name else { return }
        let folder = folder
        vault.capturing = true
        Task.detached {
            let result = Result { () throws -> SecretCapture.Report in
                let reader = SecretReader()
                let existing = VaultStore.readSecrets(in: folder, device: device)
                let (file, report) = SecretCapture.capture(refs, into: existing, key: key, read: reader.read)
                try VaultStore.writeSecrets(file, in: folder, device: device)
                return report
            }
            onMainLoop {
                vault.capturing = false
                switch result {
                case .failure(let e):
                    toastText = "Couldn't save secrets: \(e.localizedDescription)"
                case .success(let report):
                    refreshVault(device: device)
                    toastText = VaultText.describe(report)
                }
                toast.signal()
            }
        }
    }
}
