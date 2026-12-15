import Foundation

/// A Thunderbolt or USB4 cable between two computers is a network link of its own:
/// macOS calls it Thunderbolt Bridge, Windows a Thunderbolt or USB4 networking adapter.
/// Both ends give themselves link-local addresses and announce Cairn on it like on
/// Wi-Fi, so direct sync needs no setup; it just tries the cable first.
public enum CableLink {
    /// macOS's Thunderbolt Bridge is `bridge0` (rarely `bridge1`...). Internet
    /// Sharing's bridges are `bridge100` and up: those aren't cables.
    public static func isThunderboltBridge(_ interfaceName: String) -> Bool {
        guard interfaceName.hasPrefix("bridge"), let n = Int(interfaceName.dropFirst("bridge".count)) else { return false }
        return n < 100
    }

    /// The cable among the interfaces a computer was found on, if any.
    public static func cable(among interfaceNames: [String]) -> String? {
        interfaceNames.first(where: isThunderboltBridge)
    }
}
