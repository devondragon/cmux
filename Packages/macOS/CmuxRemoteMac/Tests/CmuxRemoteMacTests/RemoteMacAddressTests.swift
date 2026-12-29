import CmuxRemoteMac
import Foundation
import Network
import Testing

@Suite struct RemoteMacAddressTests {
    @Test(arguments: [
        ("studio", "studio", RemoteMacAddress.defaultPort),
        (" studio.local ", "studio.local", 47611),
        ("studio.local:5000", "studio.local", 5000),
        ("studio:65535", "studio", 65535),
        ("100.101.102.103", "100.101.102.103", 47611),
        ("fd7a:115c:a1e0::1", "fd7a:115c:a1e0::1", 47611),
        ("[fd7a:115c:a1e0::1]", "fd7a:115c:a1e0::1", 47611),
        ("[fd7a:115c:a1e0::1]:5000", "fd7a:115c:a1e0::1", 5000),
        ("fe80::1%en0", "fe80::1%en0", 47611),
    ])
    func parsesWhatPeopleType(typed: String, host: String, port: UInt16) {
        #expect(RemoteMacAddress(typed: typed) == RemoteMacAddress(host: host, port: port))
    }

    @Test(arguments: [
        "", "   ", "ssh://studio", "studio:", "studio:0", "studio:70000", "studio:+5000",
        "studio:five", "a b", "user@studio", "studio/path", "studio:1:2", ":5000",
        "[studio]", "[fd00::1", "[fd00::1]5000", "[fd00::1]:", "[fd00::1]:0", "[]", "...",
    ])
    func refusesWhatIsNotAnAddress(typed: String) {
        #expect(RemoteMacAddress(typed: typed) == nil)
    }

    @Test(arguments: [
        "fd00::1\0evil text", "[fd00::1\0/x y]:5000", "fd00::1\0", "fe80::1\0%lo0",
    ])
    func refusesTextHiddenAfterANul(typed: String) {
        #expect(RemoteMacAddress(typed: typed) == nil)
    }

    @Test(arguments: [
        "10.1", "3232235777", "0xC0A80105", "0XC0A80105", "010.0.0.1", "192.168.1.05",
        "192.168.1.256", "192.168.0x1.5", "1.2.3.4.5", "10.0.0.1.", "10.1.", "studio.42",
        "studio.0x1f:5000",
    ])
    func refusesOldIPv4Spellings(typed: String) {
        #expect(RemoteMacAddress(typed: typed) == nil)
    }

    @Test(arguments: [
        "studio2", "mac-10.local", "10.example", "studio.local.", "0xstudio", "0.0.0.0",
        "255.255.255.255", "10.0.0.1",
    ])
    func keepsNamesAndStrictIPv4(typed: String) {
        #expect(RemoteMacAddress(typed: typed)?.host == typed)
    }

    @Test(arguments: [
        (RemoteMacAddress(host: "studio", port: 47611), "studio"),
        (RemoteMacAddress(host: "studio", port: 5000), "studio:5000"),
        (RemoteMacAddress(host: "fd00::1", port: 47611), "fd00::1"),
        (RemoteMacAddress(host: "fd00::1", port: 5000), "[fd00::1]:5000"),
    ])
    func displaysWhatCanBeTypedBack(address: RemoteMacAddress, display: String) {
        #expect(address.display == display)
        #expect(RemoteMacAddress(typed: display) == address)
    }

    @Test func survivesEncoding() throws {
        let address = RemoteMacAddress(host: "studio.local", port: 5000)
        let data = try JSONEncoder().encode(address)
        #expect(try JSONDecoder().decode(RemoteMacAddress.self, from: data) == address)
    }

    @Test(arguments: [
        ("10.1.2.3", "10.0.0.2"),
        ("172.16.0.1", "172.16.0.2"),
        ("172.31.255.254", "172.31.0.2"),
        ("192.168.1.5", "192.168.1.2"),
        ("169.254.3.4", "169.254.1.1"),
        ("fe80::1%en0", "fe80::2%en0"),
        ("febf::1", "fe80::2"),
        ("fc00::1", "fd00::2"),
        ("fd00::1", "fd00::2"),
        ("fd7a:115c:a1e0::5", "fd7a:115c:a1e0::6"),
        ("::ffff:192.168.1.5", "::ffff:192.168.1.2"),
        ("192.168.1.5", "100.75.0.2"),
        ("100.64.0.0", "100.127.255.255"),
    ])
    func acceptsOnlyLocalNetworks(peer: String, local: String) {
        let rules = RemoteMacAddressRules(allowsLoopback: false)
        #expect(rules.accepts(peer: NWEndpoint.Host(peer), local: NWEndpoint.Host(local)))
        #expect(rules.canDial(NWEndpoint.Host(peer)))
    }

    @Test(arguments: [
        ("8.8.8.8", "192.168.1.2"),
        ("9.255.255.255", "10.0.0.2"),
        ("11.0.0.0", "10.0.0.2"),
        ("172.15.255.255", "172.16.0.2"),
        ("172.32.0.1", "172.16.0.2"),
        ("192.169.0.1", "192.168.1.2"),
        ("169.253.0.1", "169.254.1.1"),
        ("100.63.255.255", "100.75.0.2"),
        ("100.128.0.1", "100.75.0.2"),
        ("0.0.0.0", "192.168.1.2"),
        ("224.0.0.1", "192.168.1.2"),
        ("255.255.255.255", "192.168.1.2"),
        ("2600:1700::1", "fd00::2"),
        ("fbff::1", "fd00::2"),
        ("fec0::1", "fd00::2"),
        ("ff02::1", "fd00::2"),
        ("::", "fd00::2"),
        ("::192.168.1.5", "fd00::2"),
        ("64:ff9b::c0a8:105", "fd00::2"),
        ("::ffff:8.8.8.8", "::ffff:192.168.1.2"),
    ])
    func refusesEverythingElse(peer: String, local: String) {
        let rules = RemoteMacAddressRules(allowsLoopback: false)
        #expect(!rules.accepts(peer: NWEndpoint.Host(peer), local: NWEndpoint.Host(local)))
        #expect(!rules.canDial(NWEndpoint.Host(peer)))
    }

    @Test(arguments: [
        ("100.70.0.1", "100.75.0.2", true),
        ("100.70.0.1", "192.168.1.5", false),
        ("100.70.0.1", "fd7a:115c:a1e0::6", false),
        ("::ffff:100.70.0.1", "::ffff:100.75.0.2", true),
        ("::ffff:100.70.0.1", "::ffff:192.168.1.5", false),
    ])
    func carrierRangeNeedsATailscaleArrival(peer: String, local: String, accepted: Bool) {
        let rules = RemoteMacAddressRules(allowsLoopback: false)
        #expect(rules.accepts(peer: NWEndpoint.Host(peer), local: NWEndpoint.Host(local)) == accepted)
    }

    @Test(arguments: ["8.8.4.4", "::ffff:8.8.4.4", "2600:1700::2"])
    func publicLocalAddressIsRefused(local: String) {
        let rules = RemoteMacAddressRules(allowsLoopback: false)
        #expect(!rules.accepts(peer: NWEndpoint.Host("192.168.1.5"), local: NWEndpoint.Host(local)))
    }

    @Test(arguments: ["127.0.0.1", "127.255.0.3", "::1", "::ffff:127.0.0.1"], [false, true])
    func loopbackOnlyWhenAllowed(address: String, allowed: Bool) {
        let rules = RemoteMacAddressRules(allowsLoopback: allowed)
        let host = NWEndpoint.Host(address)
        #expect(rules.accepts(peer: host, local: host) == allowed)
        #expect(rules.accepts(peer: NWEndpoint.Host("192.168.1.5"), local: host) == allowed)
        #expect(rules.accepts(peer: host, local: NWEndpoint.Host("192.168.1.5")) == allowed)
        #expect(rules.canDial(host) == allowed)
    }

    @Test(arguments: ["studio", "studio.local", "localhost", "192.168.1.5"])
    func hostNamesAreRefused(name: String) {
        // The `.name` case is built directly, so even a numeric spelling is a name here.
        let rules = RemoteMacAddressRules(allowsLoopback: true)
        let host = NWEndpoint.Host.name(name, nil)
        let address = NWEndpoint.Host("192.168.1.2")
        #expect(!rules.accepts(peer: host, local: address))
        #expect(!rules.accepts(peer: address, local: host))
        #expect(!rules.canDial(host))
    }

    @Test(arguments: ["192.168.1.5", "fd00::1", "fe80::1%lo0"])
    func resolvesNumericAddresses(literal: String) async throws {
        let addresses = try await SystemResolver().addresses(for: literal)
        #expect(addresses == [NWEndpoint.Host(literal)])
    }

    @Test(arguments: ["fe80::1%lo0", "fe80::1%1"])
    func resolverKeepsTheZone(typed: String) async throws {
        let addresses = try await SystemResolver().addresses(for: typed)
        guard case .ipv6(let address) = try #require(addresses.first) else {
            Issue.record("Expected an IPv6 address, got \(addresses)")
            return
        }
        #expect(address.interface?.name == "lo0")
    }

    @Test(arguments: ["fe80::1%bogus9", "fe80::1%25lo0"])
    func resolverThrowsForAZoneThisMacLacks(typed: String) async {
        await #expect(throws: URLError.self) {
            _ = try await SystemResolver().addresses(for: typed)
        }
    }

    @Test func resolverThrowsWhenThereIsNoAddress() async {
        await #expect(throws: URLError.self) {
            _ = try await SystemResolver().addresses(for: "")
        }
    }

    @Test func resolverFindsTheNameOfAnAddress() async {
        #expect(await SystemResolver().name(for: .loopback) == "localhost")
    }
}
