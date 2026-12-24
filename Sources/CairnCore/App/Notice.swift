import Foundation

/// Something worth telling the user, in plain words: what happened, whether it
/// matters, and what to do about it.
public struct Notice: Equatable, Identifiable, Sendable {
    public enum Level: Int, Comparable, Sendable {
        /// Normal, nothing to fix.
        case note
        /// Needs the user's attention.
        case warning
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public var id: String
    public var level: Level
    public var title: String
    public var detail: String

    public init(id: String, level: Level, title: String, detail: String) {
        self.id = id
        self.level = level
        self.title = title
        self.detail = detail
    }

    /// "1 needs attention", "2 notes", or nil when there's nothing to say.
    public static func summary(_ notices: [Notice]) -> String? {
        let warnings = notices.filter { $0.level == .warning }.count
        if warnings > 0 { return "\(warnings) need\(warnings == 1 ? "s" : "") attention" }
        return notices.isEmpty ? nil : "\(notices.count) note\(notices.count == 1 ? "" : "s")"
    }
}

/// The scanners' terse warnings ("defaults: skipped sandboxed apps (macOS protects
/// their data): com.apple.TextEdit"), explained.
public enum ScanNotices {
    public static func explain(_ warnings: [String]) -> [Notice] {
        warnings.map(explain).enumerated().sorted { ($1.element.level, $0.offset) < ($0.element.level, $1.offset) }.map(\.element)
    }

    static func explain(_ warning: String) -> Notice {
        func notice(_ level: Notice.Level, _ title: String, _ detail: String) -> Notice {
            Notice(id: "scan:" + warning, level: level, title: title, detail: detail)
        }
        func after(_ prefix: String) -> String? { warning.hasPrefix(prefix) ? String(warning.dropFirst(prefix.count)) : nil }

        if let list = after("defaults: skipped sandboxed apps (macOS protects their data): ") {
            let apps = list.components(separatedBy: ", ").map(appName)
            let one = apps.count == 1
            return notice(.note, "\(joined(apps))\(one ? "’s" : "") settings aren’t backed up",
                          "macOS keeps \(one ? "this app’s" : "these apps’") settings private, so Cairn doesn’t read them. This is normal and there’s nothing to fix. Everything else was scanned.")
        }
        if let rest = after("defaults: skipped "), let colon = rest.range(of: ": ") {
            return notice(.warning, "Couldn’t read \(appName(String(rest[..<colon.lowerBound])))’s settings",
                          "They’re left out of backups until a scan can read them. Try Scan Again. macOS said: \(rest[colon.upperBound...])")
        }
        if after("network shares: macOS blocked") != nil {
            return notice(.note, "Finder’s favorite servers weren’t read",
                          "macOS blocked Cairn from reading them. Network shares that are connected now are still backed up. To include the favorites, allow Cairn in System Settings ▸ Privacy & Security ▸ Full Disk Access.")
        }
        if after("displays: ") != nil {
            return notice(.note, "Your display arrangement wasn’t read",
                          "No displays were on during the scan. Scan again with your displays on to include it.")
        }
        if let r = warning.range(of: ": skipped: "), let source = SetupScanner.Source(rawValue: String(warning[..<r.lowerBound])) {
            return notice(.warning, "Couldn’t scan \(source.title)",
                          "Nothing from \(source.title) is in this scan. Try Scan Again. The error was: \(warning[r.upperBound...])")
        }
        if let r = warning.range(of: ": ") {
            let file = String(warning[..<r.lowerBound]), why = String(warning[r.upperBound...])
            if why.contains("private key") {
                return notice(.note, "\(file) is left out", "It holds a private key, which Cairn never saves in a plain backup.")
            }
            if why.contains("looked like a secret") {
                return notice(.note, "Part of \(file) is left out", "Cairn \(why), such as a token or password. The rest of the file is backed up.")
            }
            if why.hasPrefix("skipped, ") {
                return notice(.warning, "\(file) isn’t backed up", "It’s \(why.dropFirst("skipped, ".count)). Copy it yourself if you need it on another computer.")
            }
            if why.hasPrefix("couldn't read it") {
                return notice(.warning, "\(file) isn’t backed up", "Cairn couldn’t read it. Check that you can open the file, then scan again.")
            }
        }
        return notice(.warning, "Something was left out of the scan", warning)
    }

    /// `com.apple.TextEdit` → `TextEdit`.
    static func appName(_ domain: String) -> String {
        let last = domain.split(separator: ".").last.map(String.init) ?? domain
        return last.prefix(1).uppercased() + last.dropFirst()
    }

    static func joined(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
