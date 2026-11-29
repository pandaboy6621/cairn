import Foundation

/// GNOME's dock favourites, following the Mac's Dock: the same apps in the same order,
/// Files first (Finder is always first in the Dock). Apple apps become their GNOME
/// counterparts; other apps are matched to the backup's Homebrew casks, then through
/// the package catalog to their Flathub, apt or Snap names. Each app gets a few
/// launcher ids to try, and the setup script pins the first one installed.
public enum DockFavorites {
    /// One Dock app: its name (to find an installed launcher by `Name=` when no id
    /// matches) and the launcher ids to try, most likely first.
    public struct Pin: Equatable, Sendable {
        public var name: String
        public var ids: [String]
    }

    public static func linux(dock: [String], packages: [PackageItem]) -> [Pin] {
        var out: [Pin] = [Pin(name: "Files", ids: ["org.gnome.Nautilus.desktop"])]
        let casks = Dictionary(packages.filter { $0.kind == .cask }.map { (key($0.id), $0) }, uniquingKeysWith: { a, _ in a })
        for path in dock {
            guard path.hasSuffix(".app") else { continue } // spacers
            let name = String((path as NSString).lastPathComponent.dropLast(4))
            var ids = gnome[name] ?? []
            if ids.isEmpty, !TaskbarPins.macOnly.contains(name) {
                let cask = casks[key(name)] ?? caskAliases[name].flatMap { casks[key($0)] }
                ids = candidates(name: name, cask: cask)
            }
            ids = ids.filter(GnomeStartupScanner.isDesktopID)
            guard !ids.isEmpty, !out.contains(where: { !Set($0.ids).isDisjoint(with: ids) }) else { continue }
            out.append(Pin(name: isSafeName(name) ? name : "", ids: ids))
        }
        return out
    }

    /// A name the script can look for in launchers: printable, no quotes or backslashes.
    static func isSafeName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 100 && s.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x7f && !"'\"\\`$".unicodeScalars.contains($0) }
    }

    /// "Visual Studio Code" and "visual-studio-code" both → "visualstudiocode".
    static func key(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }

    /// Launcher ids to try for an app: its Flatpak, apt and Snap names, then its own name.
    static func candidates(name: String, cask: PackageItem?) -> [String] {
        var ids: [String] = []
        if let cask {
            let n = PackageCatalog.names(for: cask)
            if let id = n.flatpak { ids.append("\(id).desktop") }
            if let apt = n.apt { ids += launchers[apt] ?? ["\(apt).desktop"] }
            ids += launchers[cask.id] ?? ["\(cask.id).desktop", "\(cask.id)_\(cask.id).desktop"]
        }
        let dashed = name.lowercased().replacingOccurrences(of: " ", with: "-")
        ids += ["\(dashed).desktop", "\(dashed)_\(dashed).desktop"]
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// Apple apps → GNOME's own, most likely first.
    static let gnome: [String: [String]] = [
        "Terminal": ["org.gnome.Ptyxis.desktop", "org.gnome.Terminal.desktop"],
        "iTerm": ["org.gnome.Ptyxis.desktop", "org.gnome.Terminal.desktop"],
        "Ghostty": ["com.mitchellh.ghostty.desktop", "org.gnome.Ptyxis.desktop", "org.gnome.Terminal.desktop"],
        "System Settings": ["org.gnome.Settings.desktop"],
        "System Preferences": ["org.gnome.Settings.desktop"],
        "App Store": ["snap-store_snap-store.desktop", "org.gnome.Software.desktop", "io.snapcraft.Store.desktop"],
        "Activity Monitor": ["org.gnome.SystemMonitor.desktop", "gnome-system-monitor.desktop"],
        "TextEdit": ["org.gnome.TextEditor.desktop", "org.gnome.gedit.desktop"],
        "Calculator": ["org.gnome.Calculator.desktop"],
        "Calendar": ["org.gnome.Calendar.desktop"],
        "Photos": ["org.gnome.Loupe.desktop", "org.gnome.eog.desktop"],
        "Preview": ["org.gnome.Papers.desktop", "org.gnome.Evince.desktop"],
        "Mail": ["thunderbird_thunderbird.desktop", "org.mozilla.Thunderbird.desktop", "thunderbird.desktop"],
        "Music": ["org.gnome.Music.desktop", "org.gnome.Rhythmbox3.desktop"],
        "Contacts": ["org.gnome.Contacts.desktop"],
        "Weather": ["org.gnome.Weather.desktop"],
        "Maps": ["org.gnome.Maps.desktop"],
        "Clock": ["org.gnome.clocks.desktop"],
    ]

    /// Dock names that aren't their cask's name.
    static let caskAliases: [String: String] = [
        "zoom.us": "zoom", "Visual Studio Code": "visual-studio-code", "Microsoft Teams": "microsoft-teams",
        "Docker": "docker-desktop", "Steam": "steam",
    ]

    /// Packages whose launcher isn't `<name>.desktop`.
    static let launchers: [String: [String]] = [
        "google-chrome-stable": ["google-chrome.desktop"],
        "google-chrome": ["google-chrome.desktop"],
        "firefox": ["firefox_firefox.desktop", "firefox.desktop", "org.mozilla.firefox.desktop"],
        "visual-studio-code": ["code.desktop", "code_code.desktop", "com.visualstudio.code.desktop"],
        "code": ["code.desktop", "code_code.desktop"],
        "steam": ["steam.desktop"],
        "steam-launcher": ["steam.desktop"],
        "spotify": ["spotify_spotify.desktop", "com.spotify.Client.desktop", "spotify.desktop"],
        "discord": ["discord.desktop", "discord_discord.desktop", "com.discordapp.Discord.desktop"],
        "slack": ["slack_slack.desktop", "com.slack.Slack.desktop", "slack.desktop"],
        "zoom": ["Zoom.desktop", "us.zoom.Zoom.desktop", "zoom-client_zoom-client.desktop"],
        "obsidian": ["obsidian_obsidian.desktop", "md.obsidian.Obsidian.desktop", "obsidian.desktop"],
        "1password": ["1password.desktop"],
        "bitwarden": ["bitwarden.desktop", "bitwarden_bitwarden.desktop", "com.bitwarden.desktop.desktop"],
        "vlc": ["vlc.desktop", "vlc_vlc.desktop", "org.videolan.VLC.desktop"],
    ]
}
