import Foundation

/// What changed in a snapshot, in words rather than manifest keys, for the apps'
/// history view. The CLI's `cairn snapshots --diff` keeps the exact keys.
public struct HistoryChange: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case added, removed, changed }
    public var kind: Kind
    public var text: String
    /// "On → Off", for changes.
    public var detail: String?
    /// The manifest's own name for it.
    public var raw: String
    public var id: String { "\(kind.rawValue):\(raw)" }
}

public struct HistorySection: Equatable, Identifiable, Sendable {
    public var title: String
    public var changes: [HistoryChange]
    public var id: String { title }
}

public enum HistoryText {
    static let titles: [String: String] = [
        "packages": "Packages", "apps": "App Store apps", "settings": "Settings", "layout.dock": "Dock",
        "layout.displays": "Displays", "layout.wallpaper": "Wallpaper", "layout.taskbar": "Taskbar",
        "shares": "Network shares", "dotfiles": "Developer config", "fonts": "Fonts", "sensitive": "Sensitive",
    ]

    public static func sections(_ diff: ManifestDiff) -> [HistorySection] {
        diff.sections.map { s in
            HistorySection(title: titles[s.name] ?? s.name, changes:
                s.added.map { HistoryChange(kind: .added, text: label($0, in: s.name), raw: $0) }
                + s.removed.map { HistoryChange(kind: .removed, text: label($0, in: s.name), raw: $0) }
                + s.changed.map { change($0, in: s.name) })
        }
    }

    static func change(_ c: ManifestDiff.Change, in section: String) -> HistoryChange {
        if section == "layout.dock" || section == "layout.taskbar", c.id == "order" {
            return HistoryChange(kind: .changed, text: "Order changed", detail: c.to, raw: c.id)
        }
        // Long values say nothing when shortened to the same words ("[159 items]").
        let detail = c.from == c.to ? nil : "\(word(c.from)) → \(word(c.to))"
        return HistoryChange(kind: .changed, text: label(c.id, in: section), detail: detail, raw: c.id)
    }

    static func label(_ raw: String, in section: String) -> String {
        switch section {
        case "settings":
            if raw == DefaultAppHandler.settingKey { return "Default apps" }
            return ItemLabels.title(settingKey: raw)
        case "packages":
            let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
            return parts.count == 2 ? parts[1] : raw
        case "apps":
            // "497799835 Xcode"
            let parts = raw.split(separator: " ", maxSplits: 1).map(String.init)
            return parts.count == 2 && parts[0].allSatisfy(\.isNumber) ? parts[1] : raw
        case "layout.dock", "layout.taskbar":
            let last = raw.split(separator: "/").last.map(String.init) ?? raw
            return last.hasSuffix(".app") ? String(last.dropLast(4)) : last
        case "sensitive":
            // "vault://wifi/HomeNetwork" → "HomeNetwork (Wi-Fi)"
            guard raw.hasPrefix("vault://") else { return raw }
            let parts = raw.dropFirst("vault://".count).split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return raw }
            return parts[0] == "wifi" ? "\(parts[1]) (Wi-Fi)" : parts[1]
        default: return raw
        }
    }

    private static func word(_ value: String) -> String { value == "true" ? "On" : value == "false" ? "Off" : value }

    /// "3 added, 1 removed, 2 changed", from a snapshot's `+3 -1 ~2 ~4 secrets`.
    public static func summary(_ stored: String) -> String {
        guard stored.contains("+") || stored.contains("~") else { return stored.prefix(1).uppercased() + stored.dropFirst() }
        var out: [String] = []
        let words = stored.split(separator: " ").map(String.init)
        for (i, w) in words.enumerated() {
            guard let n = Int(w.dropFirst()), n > 0 else { continue }
            if i + 1 < words.count, words[i + 1].hasPrefix("secret") { out.append("\(n) secret\(n == 1 ? "" : "s") updated"); continue }
            switch w.first {
            case "+": out.append("\(n) added")
            case "-": out.append("\(n) removed")
            case "~": out.append("\(n) changed")
            default: break
            }
        }
        return out.isEmpty ? stored : out.joined(separator: ", ")
    }
}
