<div align="center">

<img src="docs/icon.png" alt="Cairn icon" width="128" height="128">

# Cairn

**Set up a new computer in minutes, on macOS, Windows, or Linux.**

Cairn backs up, restores, and syncs your computer's *setup*: apps and packages, the Dock or taskbar,
system settings, app preferences, displays, fonts, and network shares. It never touches your files.
There's a native app for each platform, and one backup can set up a Mac, a Windows PC, or a Linux machine.

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-4B44B8?logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-first-2BB5A5)
![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)
![Status](https://img.shields.io/badge/status-early%20development-F9C74F)
![Windows app](https://img.shields.io/badge/Windows-app-2BB5A5?logo=windows&logoColor=white)
![Linux](https://img.shields.io/badge/Linux-GNOME%20app%20%2B%20CLI-2BB5A5?logo=linux&logoColor=white)

**[⬇︎ Download the latest release](https://github.com/pandaboy6621/cairn/releases/latest)** (Mac, Windows, and Linux)

<br>

<img src="docs/home.png" alt="Cairn's Home screen: setup stats and the Back Up, Restore, and Sync cards" width="860">

</div>

---

## Why Cairn?

Think **Homebrew Bundle + macprefs + a dotfiles playbook**, made cross-platform and wrapped in native
apps (SwiftUI on the Mac, a Windows app, and a GNOME app on Linux) with a checklist, snapshots, and NAS
storage. Cairn records your setup as a readable YAML manifest of *intent* ("VLC is installed", "the
Dock auto-hides"), not raw OS files, so the same manifest can set up any of the three.

> [!NOTE]
> Cairn is not a file backup like Time Machine or File History. It never backs up Documents, Photos, or other personal files. It
> stores the setup that makes a machine feel like *yours*.

## ✨ Features

### Back up

This table is what the Mac app saves. The Windows and Linux apps save their equivalents (winget, apt,
dnf and Flatpak packages, the taskbar or GNOME dock, and system settings); see
[Windows and Linux](#windows-and-linux).

| Category | What's saved |
|---|---|
| 📦 **Homebrew** | Formulae, casks, and taps you installed on purpose |
| 🛍️ **Mac App Store** | Your purchased apps, saved to install after you sign in |
| 🧭 **Dock and layout** | Dock order, spacers, and Dock, Finder, menu bar, and Mission Control settings |
| ⚙️ **System settings** | Keyboard, trackpad, sound, energy, and more |
| 🧩 **App preferences** | Allowlisted app settings, with caches, window state, IDs, and anything that looks like a token filtered out |
| 🖥️ **Displays** | Monitor arrangement, main display, resolution, refresh rate, and mirroring, matched per monitor |
| 💻 **Developer config** | `~/.gitconfig`, git ignore files, `~/.ssh/config`, and zsh, bash and fish startup files. Lines that look like tokens or passwords are left out, and a file holding a private key is skipped |
| 🔤 **Fonts** | Fonts you installed (`~/Library/Fonts`, never the system's), each kept once in the backup folder however many snapshots use it. Fonts over 50 MB are left out |
| 🌐 **Network shares** | SMB, AFP, NFS, and WebDAV shares plus Finder's Connect to Server favorites (usernames only, never passwords) |
| 🔐 **Secrets** | Wi-Fi passwords, SSH keys, credential files (GitHub CLI, npm, AWS, Docker, and more), and share passwords you choose, encrypted in your vault. VPN configurations are listed for the post-restore checklist |

### Store

- **Snapshots with history.** Each backup links to the one before it, so you can diff any two and roll back.
  Cairn writes a new snapshot only when something changed.
- **Local folder or NAS.** Point Cairn at a mounted SMB share. If the NAS is offline, snapshots wait on
  your Mac and copy over when it's back.
- **History you can read.** The Mac app's History page lists every backup with what was added, removed or
  changed since the one before, and compares any of them with your Mac.
- **Tells you when backups are stuck.** If the backup folder was renamed, or backups haven't reached it for
  a day, Cairn says so on the Home page, in the menu bar and in a notification. CLI: `cairn health`.
- **Automatic backups.** A background agent backs up on a schedule and soon after your settings change.
- **Old snapshots cleaned up (optional).** Set a limit in Settings → Backups (keep the newest N, and
  optionally under a size) and each backup removes that computer's oldest snapshots over it. The newest 3
  are always kept and other computers' snapshots are never touched. CLI:
  `cairn snapshots --clean-up --keep 50` (dry run; add `--apply`, or `--save-limits` to make it the setting).
- **Clean diffs.** Manifests are deterministic YAML with sorted keys and stable ordering.

### Restore

- **Dry run first, always.** Restore shows exactly what would change. Nothing is written until you
  press Apply (or pass `--apply`).
- **In order, from the app or the CLI.** Command Line Tools, Homebrew packages (taps, formulae, casks),
  App Store apps, secrets, settings, developer config, then the Dock and wallpaper. Press Restore in the preview, or run
  `cairn restore --from <backup> --apply`. Each item is checked afterwards against a fresh scan.
- **Config files.** Git, SSH and shell config are written back; a file that's replaced is kept as
  `~/.zshrc.before-cairn` (and so on), and a file that's a link from a dotfiles tool is left alone.
- **Fonts.** Missing fonts are copied into `~/Library/Fonts`. A font that's already there is never
  replaced, and a font whose name in the backup isn't a plain file name is skipped.
- **Settings and Dock.** Settings are written back and the affected apps restarted.
  Dock icons for apps that aren't installed yet are added back automatically once the app appears.
- **Displays.** Puts your monitors back in the same arrangement, even on a different desk.
- **Post-restore checklist.** Anything macOS insists you approve by hand (privacy permissions, iCloud,
  display rotation, share passwords) is listed for you instead of being forced.

### Sync

- **Through a NAS folder or straight between computers.** Pair Macs and PCs with a code, then choose
  what syncs: a preset, whole categories, or single items.
- **Installs and removals, with your say-so.** Cairn notices when you install or remove an app or
  Homebrew package. It asks whether your other Macs should get the change too. When they check in,
  each one shows a notification ("Studio Mac installed VLC: Install / Not on This Mac", or "Uninstall /
  Keep It"), and nothing is installed or removed without that click. Uninstalls use `brew uninstall`, or
  move an App Store app to the Trash.

### Use it your way

- **Native apps on every platform.** The Mac app has a Home dashboard, a checklist for every category
  with search and item counts, presets (Minimal, Developer, Everything), drag and drop, and a Settings
  window. The Windows app and the Linux GNOME app cover back up, set up, the vault, and sync.
- **Full CLI.** Everything the app does, `cairn` does too, so it's scriptable.
- **Keeps itself up to date.** Cairn checks GitHub Releases a minute after it opens and every 6 hours,
  and installs a new version on its own (Settings → Updates turns either off). An update is installed
  only if it matches the release's checksum, bundle id, version and code signature, and never during a
  restore, scan or backup. **Cairn → Check for Updates…** (also in the menu bar icon) checks on demand.
  The Windows and Linux apps do the same.
- **Safe by design.** Scanning is read-only and runs through a command allowlist. Secrets are never logged.

## 🗺️ Roadmap

| # | Milestone | Status |
|---|---|---|
| 1 | Manifest format, `cairn scan`, `cairn diff` | ✅ Done |
| 2 | SwiftUI checklist app, export manifests | ✅ Done |
| 3 | Snapshots, NAS storage, automatic backups, network shares | ✅ Done |
| 4 | 🔐 Encrypted vault: Wi-Fi networks, SSH keys, API tokens, share passwords, VPN list | ✅ Done |
| 5 | Full restore: Xcode tools → Homebrew → packages → App Store → settings → layout | 🚧 In progress (all steps built, Restore button in the app; VM testing) |
| 6 | 🔄 Sync between your computers, auto-discovered on your network | 🚧 In progress (NAS or device-to-device, pairing with codes, installs and removals confirmed on each Mac; VM testing) |
| 7 | 🪟 **Windows** (winget) and 🐧 **Linux** (apt, dnf, Flatpak) | 🚧 In progress (Windows app: back up, set up, vault, sync between PCs and from Macs. Linux: GNOME app, `cairn` CLI, and setup kits) |
| 8 | ✍️ Signed and notarized releases | Planned (needs an Apple Developer ID; Windows code signing) |

### Windows and Linux

Cairn's manifest describes what you want, not how one OS stores it, so one backup works on all three.

**Windows app** (download the `Windows-x64` zip from the [latest release](https://github.com/pandaboy6621/cairn/releases/latest),
unzip, run `Cairn.exe`; see [Getting started](#-getting-started) if Windows blocks it):

- **Back up a PC:** winget and Microsoft Store programs, Windows settings, taskbar pins in order, fonts, and
  Git and SSH config, into the same snapshot folders as the Mac app (one NAS share can hold both). Automatic
  backups on a schedule.
- **Set up a PC from any backup,** Mac or PC: tick what you want, Preview, then Set up. Homebrew
  packages become winget packages, the Dock becomes the taskbar, matching settings carry over.
- **Encrypted vault** that opens the Mac's: Wi-Fi passwords and SSH keys travel encrypted.
- **Sync:** PCs sync with each other through a NAS folder or directly (paired with a code), and take
  your Macs' changes translated for Windows. Macs leave PCs' changes alone.

See [`windows/README.md`](windows/README.md) to build it. The app isn't code-signed yet, so SmartScreen
warns the first time (More info → Run anyway).

**Linux app** (the AppImage or `.deb` from the [latest release](https://github.com/pandaboy6621/cairn/releases/latest);
needs Ubuntu 26.04 or newer, or another distro with GNOME 50-era libraries):

- **A GNOME app** with Home, Restore, Sync and the encrypted vault, reading and writing the same backups
  as the Mac and Windows apps.
- **Automatic backups** on a systemd user timer, plus notifications for backups, waiting sync changes and
  updates.
- **The `cairn` CLI** runs on Linux too (`cairn scan` reads a Linux machine).

**Setup kits, no app needed:** **File → Export for Windows…** (or Linux, or `cairn export windows|linux`)
turns a backup into a kit for a PC:

- **Windows:** double-click `Cairn Setup.cmd` for a window: tick what you want, preview it, then set
  it up. Behind it, `setup.ps1` installs packages with `winget` (skipping what's there, and leaving
  out a second office suite if you use Microsoft Office), sets a few matching settings (dark mode,
  file extensions, hidden files, clock seconds, always-visible scroll bars), and pins your Dock's
  apps to the taskbar in the same order. `winget.json` works with `winget import` too.
- **Linux:** `setup.sh` installs tools with `apt` or `dnf`, apps from Flathub, and the GNOME
  settings that match yours: dark style, hidden files, touchpad scrolling and tapping, key repeat
  speed and delay, clock, scroll bars, interface sounds, and (on Ubuntu) Dock position and auto-hide.
- **Git and SSH config** (`~/.gitconfig`, `~/.ssh/config`...) go in the kit's `dotfiles` folder and the
  script puts them in place, keeping any file it replaces as `.before-cairn`. Mac-only lines (Keychain,
  Homebrew paths) are commented out; on Windows the Keychain credential helper becomes Git Credential
  Manager. Shell config (`~/.zshrc`...) comes along to read, not installed: it was written for a Mac.
- **`CHECKLIST.md`:** what to do by hand: packages with no known equivalent, App Store apps, and
  network shares (as `\\server\share` on Windows).

Both scripts only list what they would do until you run them with `-Apply` / `--apply`. Homebrew
names are matched through a built-in catalog, checked against winget-pkgs, Flathub, Ubuntu and Fedora
by `scripts/check-catalog.py`; a package's own `resolvers` in the manifest win:

```yaml
packages:
  - id: vlc
    kind: cask
    resolvers: { brew: vlc, winget: VideoLAN.VLC, flatpak: org.videolan.VLC }
    include: true
```

Mac-only packages and settings are kept in the backup and listed in the checklist, never lost.
Secrets are never exported: they stay encrypted in your backup.

### Encryption (milestone 4)

Sensitive items are encrypted per item with AES-256-GCM, under a vault key wrapped by your password
(PBKDF2-SHA256, 600,000+ iterations) and a one-time recovery key. Everything else stays plain YAML so
you can read and diff it.

---

## 🚀 Getting started

**Download:** the [latest release](https://github.com/pandaboy6621/cairn/releases/latest) has `Cairn.app`
for the Mac, `Cairn.exe` for Windows, and an AppImage and a `.deb` for Linux. The Mac and Windows apps
aren't signed yet, so each system warns the first time.

**Mac install:**

1. Unzip `Cairn-<version>-macOS.zip` and move `Cairn.app` to Applications.
2. Right-click Cairn.app and choose Open. If macOS says the app is damaged, or it won't open and
   System Settings → Privacy & Security has no Open Anyway button, clear the download quarantine flag
   in Terminal and open it again:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Cairn.app
   ```

   This only removes the "downloaded from the internet" mark from Cairn.app; it doesn't change any
   system security setting. Do this only for a copy you downloaded from this repository's releases.

**Windows install:**

1. Unzip `Cairn-<version>-Windows-x64.zip` into a folder of its own, such as `C:\Users\<you>\Apps\Cairn`.
   Use Extract All, not the zip's preview window (Cairn.exe needs the files next to it).
2. Run `Cairn.exe`. When SmartScreen says "Windows protected your PC", choose More info → Run anyway.
3. If there's no Run anyway button, or Windows blocks the app's files, clear the downloaded-file mark
   in PowerShell and run it again. Point it at the folder you unzipped into:

   ```powershell
   Get-ChildItem -Recurse "$env:USERPROFILE\Apps\Cairn" | Unblock-File
   ```

   Or unblock the zip before unzipping it: right-click it → Properties → tick Unblock → OK. Like the
   Mac command, this only removes the "downloaded from the internet" mark from Cairn's files. If Smart
   App Control is on, it blocks unsigned apps outright and there's no way past it for one app; Cairn
   will run there once releases are code-signed.

**Linux install:**

- **`.deb`:** double-click `cairn_<version>_amd64.deb` to install it with App Center, or run
  `sudo apt install ./cairn_<version>_amd64.deb`.
- **AppImage:** make it executable and open it; it adds itself to the app grid the first time it runs:

  ```bash
  chmod +x Cairn-<version>-x86_64.AppImage
  ./Cairn-<version>-x86_64.AppImage
  ```

**Or build it yourself.** For the Mac app you'll need macOS 14 or later on Apple Silicon, and Swift 5.9 or later (the Command Line Tools are
enough; you don't need Xcode). Optional, for scanning: Homebrew and `mas` (`brew install mas`).

Build `Cairn.app` and put it in `~/Applications`:

```bash
scripts/build-app.sh --install
```

Without `--install` it only builds `dist/Cairn.app`. The CLI is bundled inside at
`Cairn.app/Contents/MacOS/cairn`.

Build and run the tests:

```bash
swift build
swift test
```

<details>
<summary><b>CLI reference</b></summary>

```bash
# Scan to stdout or a file; limit scanners; add a preferences domain
cairn scan
cairn scan -o ~/Desktop/mac.yaml
cairn scan --only brew,mas
cairn scan --only defaults --domain com.example.SomeApp

# Compare two manifests (exit 0 = same, 1 = different)
cairn diff old.yaml new.yaml

# Save a snapshot (only if something changed), to the app's folder or a NAS
cairn backup
cairn backup --to /Volumes/NAS/Cairn

# Snapshot history and what changed
cairn health                             # are backups reaching the backup folder? (--scan explains what's left out)
cairn snapshots
cairn snapshots --diff
cairn snapshots --diff 2026-11-20 2026-11-21-101500

# Restore or roll back (dry run until --apply)
cairn restore --from 2026-11-20-090000
cairn restore --from backup.yaml --apply
# Saved Wi-Fi passwords are decrypted only with --apply, after the vault password
# (prompted, or --password-stdin); they never appear in output or a command line

# Dock icons waiting for their apps; display arrangement
cairn dock --resume
cairn displays --from backup.yaml --apply

# Automatic backups
cairn auto-backup on --every 60
cairn auto-backup status
cairn nas on            # connect the backup folder's NAS share when it answers (also over a VPN)
cairn nas connect       # connect it now

# Encryption vault for Sensitive items (prompts without echo)
cairn vault init            # shows the one-time recovery key
cairn vault check
cairn vault change-password --recovery
cairn vault secrets                      # Wi-Fi, SSH keys, credential files, share passwords, VPNs
cairn vault secrets --name "Home"       # save one (macOS asks to approve Keychain reads)
cairn vault remember                     # keep the vault key in this Mac's Keychain (forget undoes)

cairn sync mode direct                   # or folder (through the backup folder / NAS, the default)
                                         # direct sync tries a Thunderbolt/USB4 cable between the two first
cairn sync folder --connect smb://nas.local/Backups Cairn  # sync through a folder on a NAS share (or any path)
cairn sync on                            # preset: portable (default), everything, or nothing
cairn sync id                            # this Mac's device ID
cairn sync pair                          # Macs found on the network; then --to <name> (both show a code)
cairn sync pair <ID>                     # or pair by typing the other Mac's ID (on both Macs)
cairn sync requests                      # Macs in the shared folder asking to sync; accept / ignore <ID>
cairn sync                               # what a sync would do; changes nothing
cairn sync now                           # publish this Mac's changes, list ones from other Macs
cairn sync now --apply                   # also bring those in (shown first, then checked)
cairn sync scope layout:dock synced      # a category or one item: synced, this-mac, ignored, default
cairn sync resolve <id> --theirs --apply # settle a conflict (or --mine, --skip)
cairn sync resolve <id> --share          # an app installed/removed here: ask the other Macs (or --keep-here)
cairn sync resolve <id> --uninstall      # an app another Mac removed: shows the removal; --apply runs it
cairn sync devices
cairn export windows --out ~/Desktop    # or linux: a setup kit for a PC (from the newest snapshot)

cairn update            # is there a newer Cairn? (dry run)
cairn update --apply    # download, check, and install it over this Cairn.app

cairn cli status        # the app puts cairn on your PATH by itself (Settings ▸ Command Line)
cairn cli remove        # take it off; `cairn cli install` puts it back
```

While developing, use `swift run cairn …` and `swift run CairnApp`.

</details>

<details>
<summary><b>What gets scanned</b></summary>

| Scanner    | Reads |
|------------|-------|
| `brew`     | `brew leaves --installed-on-request`, `brew list --cask`, `brew tap` |
| `mas`      | `mas list` |
| `dock`     | `defaults export com.apple.dock -` (tile order and Dock settings) |
| `defaults` | `defaults export <domain> -` for an allowlist of Apple and common third-party apps |
| `displays` | CoreGraphics display list and modes; serial numbers are stored only as a short hash |
| `shares`   | `mount` (network filesystems) and Finder's Connect to Server favorites |
| `wifi`     | `networksetup -listpreferredwirelessnetworks` on the detected Wi-Fi port (names only) |

Every command goes through a read-only allowlist (`CommandPolicy.readOnly`), so a scanner can't run
`defaults write`, `brew install`, and so on.

</details>

<details>
<summary><b>How snapshots are stored</b></summary>

Snapshots live in the backup folder as `snapshots/<device>/<yyyy-MM-dd-HHmmss>/`, each holding a
`manifest.yaml` and a `snapshot.yaml`. The `snapshot.yaml` records the parent snapshot, what triggered
the backup, a `+added -removed ~changed` summary, and the items you unchecked, so later backups keep
your selection. If the backup folder is an unmounted NAS share, snapshots wait in
`~/Library/Application Support/Cairn/Queue` and are copied on the next run that can reach it. Cairn
never creates a missing folder under `/Volumes`.

</details>

<details>
<summary><b>Developer notes</b></summary>

- One Swift package: `CairnCore` (model, scanners, restorers, storage), the `cairn` CLI, and `CairnApp` (SwiftUI).
- Only two dependencies: [Yams](https://github.com/jpsim/Yams) and [swift-argument-parser](https://github.com/apple/swift-argument-parser).
- Unit tests use recorded command output, never live `brew` or `defaults`.
- Restore is tested only in throwaway macOS VMs (`scripts/vm.sh`, using [Tart](https://tart.run)), never on a real account.
- Debug builds can screenshot their own window: `CAIRN_SNAPSHOT=/tmp/cairn.png swift run CairnApp`.
- Design notes live in [CLAUDE.md](CLAUDE.md).

</details>

## License

Cairn is free software under the [GNU General Public License, version 3 or later](LICENSE) (GPL-3.0-or-later).

<div align="center">
<sub>A cairn is a stack of stones that marks the trail, so whoever comes next finds the way.</sub>
</div>
