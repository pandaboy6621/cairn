using System.Net;
using Cairn.Core;
using Xunit;

namespace Cairn.Core.Tests;

public sealed class CableLinkTests
{
    [Theory]
    [InlineData("Thunderbolt(TM) Networking", true)]
    [InlineData("USB4(TM) P2P Network Adapter", true)]
    [InlineData("Intel(R) Wi-Fi 6E AX211 160MHz", false)]
    [InlineData("Realtek PCIe 2.5GbE Family Controller", false)]
    public void KnowsCableAdapters(string description, bool cable) => Assert.Equal(cable, CableLink.IsCableAdapter(description));

    [Fact]
    public void TriesTheCableFirst()
    {
        var cables = new List<(IPAddress, int)> { (IPAddress.Parse("169.254.10.20"), 16) };
        var order = CableLink.Order(new[] { "fe80::1", "192.168.1.30", "fd00::5", "169.254.77.8", "192.168.1.30" }, cables);
        Assert.Equal(new[] { "169.254.77.8", "192.168.1.30", "fd00::5" }, order);
    }

    [Fact]
    public void WithoutACableKeepsIPv4First()
    {
        var order = CableLink.Order(new[] { "fd00::5", "192.168.1.30", "not an address" }, new List<(IPAddress, int)>());
        Assert.Equal(new[] { "192.168.1.30", "fd00::5" }, order);
    }
}
