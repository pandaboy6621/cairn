/// Decides which commands a runner may execute.
///
/// Scanning must never write system state, so scanners use `.readOnly`: an
/// explicit allowlist of read-only invocations. Anything else is refused before
/// a process is started. Restore (Milestone 5) will get its own policy.
public struct CommandPolicy: Sendable {
    private let check: @Sendable (Command) -> Bool

    public init(_ check: @escaping @Sendable (Command) -> Bool) {
        self.check = check
    }

    public func allows(_ command: Command) -> Bool { check(command) }

    public static let readOnly = CommandPolicy { command in
        let args = command.arguments
        switch command.program {
        case "brew":
            // `brew tap` with no arguments lists taps; with arguments it adds one.
            if args == ["tap"] { return true }
            if args == ["--version"] { return true }
            guard let sub = args.first else { return false }
            return ["list", "leaves"].contains(sub)
        case "mas":
            return args == ["list"] || args == ["version"]
        case "defaults":
            // `defaults export <domain> -` writes to stdout only. (`defaults domains`
            // is left out on purpose: it reads other apps' sandbox containers.)
            if args.count == 3, args[0] == "export", args[2] == "-" { return true }
            return args.first == "read" || args.first == "read-type"
        case "scutil":
            return (args.count == 2 && args[0] == "--get") || args == ["--nc", "list"]
        case "sw_vers":
            return true
        case "xcode-select":
            return args == ["-p"]
        case "system_profiler":
            return args == ["SPDisplaysDataType", "-json"]
        case "mount":
            // With no arguments, `mount` only lists what's mounted.
            return args.isEmpty
        case "networksetup":
            // Listing ports and saved Wi-Fi network names; never passwords.
            return args == ["-listallhardwareports"]
                || (args.count == 2 && args[0] == "-listpreferredwirelessnetworks")
        // Linux: listing packages and reading settings; nothing that installs or sets.
        case "apt-mark":
            return args == ["showmanual"]
        case "dpkg-query":
            return args == ["-W", AptScanner.dpkgFormat]
        case "apt-cache":
            // Where installed packages come from; plain package names only.
            return args.count >= 2 && args[0] == "policy" && args.dropFirst().allSatisfy { PlatformExport.valid($0) != nil }
        case "gzip":
            // The installer's package list, or apt's rotated history logs.
            return args.count == 2 && args[0] == "-dc"
                && (args[1] == AptScanner.installerList
                    || (args[1].hasPrefix("/var/log/apt/") && !args[1].contains("..")
                        && AptScanner.isRotatedHistory(String(args[1].dropFirst("/var/log/apt/".count)))))
        case "flatpak":
            return args == ["list", "--app", "--columns=application"]
        case "snap":
            return args == ["list"]
        case "nmcli":
            // Saved connections' names and types; never secrets (that's secretReads).
            return args == LinuxWiFiScanner.listArgs
        case "gsettings":
            return args.count == 3 && args[0] == "get"
        case "plutil":
            // Converting Finder's shared file lists to stdout; never in place.
            return args.count == 5 && args[0...3] == ["-convert", "xml1", "-o", "-"]
                && args[4].contains("/Library/Application Support/com.apple.sharedfilelist/")
                && (args[4].hasSuffix(".sfl3") || args[4].hasSuffix(".sfl2"))
        default:
            return false
        }
    }

    /// Updating Cairn itself: unzipping a downloaded update and checking its code
    /// signature, both inside a temporary folder. Nothing else.
    public static let update = CommandPolicy { command in
        let args = command.arguments
        guard !args.contains(where: { $0.contains("..") }) else { return false }
        switch command.program {
        case "ditto":
            return args.count == 4 && args[0] == "-x" && args[1] == "-k"
                && args[2].hasSuffix("/update.zip") && args[3].hasSuffix("/unpacked")
        case "codesign":
            return args.count == 4 && args[0...2] == ["--verify", "--deep", "--strict"] && args[3].hasSuffix("/unpacked/Cairn.app")
        default:
            return false
        }
    }

    /// Restore: everything `readOnly` allows, plus writing one preference key at a
    /// time, restarting the few processes that cache preferences, and loading or
    /// unloading Cairn's own LaunchAgents.
    public static let restore = CommandPolicy { command in
        if readOnly.allows(command) { return true }
        let args = command.arguments
        switch command.program {
        case "defaults":
            return args.count == 4 && args[0] == "write"
        case "killall":
            return args.count == 1 && ["Dock", "Finder", "SystemUIServer", "ControlCenter"].contains(args[0])
        case "launchctl":
            return agents.allows(command)
        case "brew":
            // One tap or one package at a time, by name (never a flag or a path).
            func isName(_ s: String) -> Bool { !s.isEmpty && !s.hasPrefix("-") && !s.hasPrefix("/") && !s.contains("..") }
            if args.count == 2 && args[0] == "tap" { return isName(args[1]) }
            return args.count == 3 && args[0] == "install" && ["--formula", "--cask"].contains(args[1]) && isName(args[2])
        case "mas":
            // `mas install` needs root and would hang waiting for a password, so
            // App Store apps are listed for the user instead (mas 7, VM testing).
            return false
        case "xcode-select":
            return args == ["--install"]
        case "ssh-keygen":
            // Only printing a key's public half, with an empty passphrase so it can't prompt.
            return args.count == 5 && Array(args[0...3]) == ["-y", "-P", "", "-f"]
                && args[4].contains("/.ssh/") && !args[4].hasSuffix(".pub")
        case "osascript":
            // Only switching Dark Mode on or off.
            #if os(macOS)
            return args.count == 2 && args[0] == "-e"
                && [MacRestorer.darkModeScript(true), MacRestorer.darkModeScript(false)].contains(args[1])
            #else
            return false
            #endif
        default:
            return false
        }
    }

    /// Everything `readOnly` allows, plus uninstalling one Homebrew formula or cask
    /// by name. Only used after the user confirmed that one removal.
    public static let uninstall = CommandPolicy { command in
        if readOnly.allows(command) { return true }
        let args = command.arguments
        guard command.program == "brew", args.count == 3, args[0] == "uninstall",
              ["--formula", "--cask"].contains(args[1]) else { return false }
        let name = args[2]
        return !name.isEmpty && !name.hasPrefix("-") && !name.hasPrefix("/") && !name.contains("..")
    }

    /// Everything `readOnly` allows, plus loading and unloading Cairn's own user
    /// LaunchAgents (and no others) in the user's GUI session.
    public static let agents = CommandPolicy { command in
        if readOnly.allows(command) { return true }
        let args = command.arguments
        guard command.program == "launchctl" else { return false }
        for label in CairnLaunchAgent.labels {
            if args.count == 3, args[0] == "bootstrap", args[1].hasPrefix("gui/"),
               args[2].hasSuffix("/Library/LaunchAgents/\(label).plist") { return true }
            if args.count == 2, args[0] == "bootout", args[1].hasPrefix("gui/"), args[1].hasSuffix("/\(label)") { return true }
        }
        return false
    }

    /// Only Cairn's own desktop notifications (DesktopNotification): one exact
    /// gdbus call to org.gtk.Notifications under Cairn's app id.
    public static let notifications = CommandPolicy { command in
        let a = command.arguments
        return command.program == "gdbus" && a.count == 11
            && Array(a[0...8]) == ["call", "--session", "--dest", "org.gtk.Notifications", "--object-path", "/org/gtk/Notifications",
                                   "--method", "org.gtk.Notifications.AddNotification", DesktopNotification.appID]
            && ["backup", "sync", "update"].contains(a[9])
    }

    /// Everything `readOnly` allows, plus `systemctl --user` on Cairn's own
    /// auto-backup units (and no others): reload, enable/disable, start/stop.
    public static let systemdUser = CommandPolicy { command in
        if readOnly.allows(command) { return true }
        let args = command.arguments
        guard command.program == "systemctl", args.first == "--user", args.count >= 2 else { return false }
        if args == ["--user", "daemon-reload"] { return true }
        var rest = Array(args.dropFirst())
        let verb = rest.removeFirst()
        guard ["enable", "disable", "start", "stop"].contains(verb) else { return false }
        if rest.first == "--now" { rest.removeFirst() }
        return !rest.isEmpty && rest.allSatisfy { SystemdAutoBackup.units.contains($0) }
    }

    /// Everything `readOnly` allows, plus reading one saved Wi-Fi or network
    /// share password from the Keychain. Only the vault's capture step uses
    /// this, and macOS asks the user to approve each read.
    public static let secretReads = CommandPolicy { command in
        readOnly.allows(command) || isWiFiPasswordRead(command) || isSharePasswordRead(command)
            || isLinuxWiFiPasswordRead(command)
    }

    /// `nmcli --show-secrets --get-values 802-11-wireless-security.psk connection show id <name>`.
    static func isLinuxWiFiPasswordRead(_ command: Command) -> Bool {
        let a = command.arguments
        return command.program == "nmcli" && a.count == 7 && Array(a[0...5]) == Array(LinuxWiFiPasswords.command(name: "").arguments[0...5])
            && !a[6].isEmpty
    }

    static func isWiFiPasswordRead(_ command: Command) -> Bool {
        let a = command.arguments
        return command.program == "security" && a.count == 6
            && Array(a[0...4]) == ["find-generic-password", "-D", WiFiPasswords.kind, "-w", "-a"]
            && !a[5].isEmpty
    }

    /// `security find-internet-password -r <smb |afp > -s <host> -a <user> -w`.
    static func isSharePasswordRead(_ command: Command) -> Bool {
        let a = command.arguments
        return command.program == "security" && a.count == 8
            && a[0] == "find-internet-password" && a[1] == "-r" && SharePasswords.protocols.values.contains(a[2])
            && a[3] == "-s" && !a[4].isEmpty && a[5] == "-a" && !a[6].isEmpty && a[7] == "-w"
    }

    /// For tests only.
    public static let allowAll = CommandPolicy { _ in true }
}
