import CMUXMobileCore
import Foundation
import SystemConfiguration

/// Fork: where other Macs can reach this one.
struct RemoteMacLocalAddresses: Equatable, Sendable {
    /// This Mac's `.local` name, or empty text when it has none.
    let hostName: String
    /// This Mac's Tailscale IPv4 address, if it has one.
    let tailscaleAddress: String?
    /// The name that leads to ``tailscaleAddress``. It takes a lookup, so ``RemoteMacAddressBook`` adds it later.
    var tailscaleName: String?

    /// - Parameters:
    ///   - localHostName: The name without `.local`.
    ///   - interfaces: The addresses of this Mac's network interfaces.
    init(localHostName: String?, interfaces: [RemoteMacInterfaceAddress]) {
        hostName = localHostName.map { "\($0).local" } ?? ""
        // Internet providers and other VPNs use `100.64.0.0/10` too. Only Tailscale gives the same
        // interface an address in its own IPv6 range.
        let tailscale = Set(interfaces.filter { CmxTailscalePeerAddress($0.address)?.family == .ipv6 }.map(\.interface))
        tailscaleAddress = interfaces.first {
            tailscale.contains($0.interface) && CmxTailscalePeerAddress($0.address)?.family == .ipv4
        }?.address
    }

    /// Asks the system, for everything but the Tailscale name. This contacts nobody, but can take a
    /// moment, so keep it off the main actor.
    static func current() -> RemoteMacLocalAddresses {
        RemoteMacLocalAddresses(
            localHostName: SCDynamicStoreCopyLocalHostName(nil) as String?, interfaces: RemoteMacInterfaceAddress.all()
        )
    }
}
