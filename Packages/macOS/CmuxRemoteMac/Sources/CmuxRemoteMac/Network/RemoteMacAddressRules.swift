import Network

/// Decides which network addresses a paired Mac may connect from or be dialed at.
///
/// Only local networks and Tailscale are allowed: the private IPv4 ranges,
/// IPv4 and IPv6 link-local, IPv6 unique local (which holds Tailscale's IPv6
/// range), and `100.64.0.0/10`. Anything else is refused, including host names.
/// The check reads the address bytes, and an IPv4 address written as IPv6 is
/// judged as IPv4.
///
/// The host asks ``accepts(peer:local:)`` before encryption starts. It refuses a
/// connection that a router forwards from the internet with its original address.
public struct RemoteMacAddressRules: Sendable {
    /// The kinds of address that are allowed somewhere.
    private enum Kind {
        /// A private, link-local or unique local address.
        case localNetwork
        /// `100.64.0.0/10`, which Tailscale and internet providers both use.
        case carrierRange
        /// An address of this Mac, allowed only in tests and debug builds.
        case loopback
    }

    private let allowsLoopback: Bool
    private var allowsCarrierRange = true

    /// Makes the rules.
    ///
    /// - Parameter allowsLoopback: Whether `127.0.0.0/8` and `::1` are allowed.
    ///   Pass true only in debug builds and tests.
    public init(allowsLoopback: Bool) {
        self.allowsLoopback = allowsLoopback
    }

    /// The same rules without Tailscale's IPv4 range and without its part of the IPv6 unique local range.
    func withoutTailscale() -> RemoteMacAddressRules {
        var rules = self
        rules.allowsCarrierRange = false
        return rules
    }

    /// Whether a host may keep an incoming connection.
    ///
    /// Both ends need an allowed address. A peer in `100.64.0.0/10` must also
    /// arrive on an address in that range, because otherwise it may be a
    /// stranger on an internet provider's network.
    ///
    /// - Parameters:
    ///   - peer: The address of the other end.
    ///   - local: The address of this Mac that the connection arrived on.
    /// - Returns: False for a refused or unrecognized address.
    public func accepts(peer: NWEndpoint.Host, local: NWEndpoint.Host) -> Bool {
        guard let peerKind = kind(of: peer), let localKind = kind(of: local) else { return false }
        return peerKind != .carrierRange || localKind == .carrierRange
    }

    /// Whether a laptop may try this address.
    ///
    /// A typed name can resolve to a public address, which the host would refuse.
    ///
    /// Connect to the exact `NWEndpoint.Host` value that was checked, never to
    /// the typed name again, because a second lookup can give a different address.
    ///
    /// - Parameter host: A numeric address. Resolve a name first.
    /// - Returns: False for a refused or unrecognized address.
    public func canDial(_ host: NWEndpoint.Host) -> Bool {
        kind(of: host) != nil
    }

    /// The allowed kind of an address, or nil when it is refused.
    private func kind(of host: NWEndpoint.Host) -> Kind? {
        switch host {
        case .ipv4(let address):
            return kind(ofIPv4: [UInt8](address.rawValue))
        case .ipv6(let address):
            return kind(ofIPv6: [UInt8](address.rawValue))
        case .name:
            return nil
        @unknown default:
            return nil
        }
    }

    private func kind(ofIPv4 bytes: [UInt8]) -> Kind? {
        guard bytes.count == 4 else { return nil }
        switch (bytes[0], bytes[1]) {
        case (10, _), (172, 16...31), (192, 168), (169, 254):
            return .localNetwork
        case (100, 64...127):
            return allowsCarrierRange ? .carrierRange : nil
        case (127, _):
            return allowsLoopback ? .loopback : nil
        default:
            return nil
        }
    }

    private func kind(ofIPv6 bytes: [UInt8]) -> Kind? {
        guard bytes.count == 16 else { return nil }
        // `::ffff:0:0/96` carries an IPv4 address.
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return kind(ofIPv4: Array(bytes[12...]))
        }
        // Tailscale's is `fd7a:115c:a1e0::/48`.
        if !allowsCarrierRange, bytes.starts(with: [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0]) { return nil }
        // Unique local is `fc00::/7`, link-local is `fe80::/10`.
        if bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) {
            return .localNetwork
        }
        if bytes[0..<15].allSatisfy({ $0 == 0 }), bytes[15] == 1 {
            return allowsLoopback ? .loopback : nil
        }
        return nil
    }
}
