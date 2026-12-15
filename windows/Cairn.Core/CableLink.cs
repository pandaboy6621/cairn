using System.Net;
using System.Net.Sockets;

namespace Cairn.Core;

/// A Thunderbolt or USB4 cable between two computers is a network link of its own:
/// Windows shows it as a Thunderbolt or USB4 networking adapter, macOS as Thunderbolt
/// Bridge. Both ends give themselves link-local addresses and announce Cairn on it like
/// on Wi-Fi, so direct sync needs no setup; it just tries the cable first.
public static class CableLink
{
    /// "Thunderbolt(TM) Networking", "USB4(TM) P2P Network Adapter" and the like.
    public static bool IsCableAdapter(string description) =>
        description.Contains("Thunderbolt", StringComparison.OrdinalIgnoreCase) ||
        description.Contains("USB4", StringComparison.OrdinalIgnoreCase);

    /// The order to try a found computer's addresses in: on a cable's network first,
    /// then other IPv4, then IPv6 (not link-local: that needs a scope the address lacks).
    public static List<string> Order(IEnumerable<string> addresses, IReadOnlyList<(IPAddress Address, int PrefixLength)> cables)
    {
        var parsed = addresses.Select(a => IPAddress.TryParse(a, out var ip) ? ip : null).OfType<IPAddress>()
            .Where(ip => !(ip.AddressFamily == AddressFamily.InterNetworkV6 && ip.IsIPv6LinkLocal)).Distinct().ToList();
        return parsed.OrderBy(ip => OnCable(ip, cables) ? 0 : ip.AddressFamily == AddressFamily.InterNetwork ? 1 : 2)
            .Select(ip => ip.ToString()).ToList();
    }

    /// Whether `address` is on one of the cables' networks.
    public static bool OnCable(IPAddress address, IReadOnlyList<(IPAddress Address, int PrefixLength)> cables) =>
        cables.Any(c => SameNetwork(address, c.Address, c.PrefixLength));

    static bool SameNetwork(IPAddress a, IPAddress b, int prefixLength)
    {
        if (a.AddressFamily != AddressFamily.InterNetwork || b.AddressFamily != AddressFamily.InterNetwork) return false;
        var x = a.GetAddressBytes();
        var y = b.GetAddressBytes();
        for (var bit = 0; bit < Math.Clamp(prefixLength, 0, 32); bit++)
        {
            var mask = 0x80 >> (bit % 8);
            if ((x[bit / 8] & mask) != (y[bit / 8] & mask)) return false;
        }
        return true;
    }
}
