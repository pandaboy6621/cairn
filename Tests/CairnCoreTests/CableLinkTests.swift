import Testing
@testable import CairnCore

@Suite struct CableLinkTests {
    @Test func picksThunderboltBridgeNotInternetSharing() {
        #expect(CableLink.isThunderboltBridge("bridge0"))
        #expect(CableLink.isThunderboltBridge("bridge1"))
        #expect(!CableLink.isThunderboltBridge("bridge100"))
        #expect(!CableLink.isThunderboltBridge("en0"))
        #expect(!CableLink.isThunderboltBridge("bridge"))
        #expect(CableLink.cable(among: ["en0", "bridge100", "bridge0"]) == "bridge0")
        #expect(CableLink.cable(among: ["en0", "utun4"]) == nil)
    }
}
