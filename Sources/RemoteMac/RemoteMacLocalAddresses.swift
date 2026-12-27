import CMUXMobileCore
import CmuxMobileHost
import Foundation
import SystemConfiguration

/// Fork: where other Macs can reach this one. Asking contacts nobody.
struct RemoteMacLocalAddresses: Sendable {
    private let ipv4Addresses: @Sendable () -> [String]

    /// - Parameter ipv4Addresses: Lists the IPv4 addresses of this Mac's network interfaces.
    init(
        ipv4Addresses: @escaping @Sendable () -> [String] = { MobileHostNetworkPathMonitor.systemLocalIPv4Addresses() }
    ) {
        self.ipv4Addresses = ipv4Addresses
    }

    /// This Mac's `.local` name, or empty text when it has none.
    func hostName() -> String {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String? else { return "" }
        return "\(name).local"
    }

    /// This Mac's Tailscale IPv4 address, if it has one.
    func tailscaleAddress() -> String? {
        ipv4Addresses().first { CmxTailscalePeerAddress($0) != nil }
    }
}
