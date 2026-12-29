import Network

/// Finds the name that other Macs can type instead of this Mac's Tailscale address.
public struct RemoteMacTailscaleName: Sendable {
    private let resolver: any RemoteMacNaming

    /// Makes a finder.
    ///
    /// - Parameter resolver: The name service to ask.
    public init(resolver: any RemoteMacNaming = SystemResolver()) {
        self.resolver = resolver
    }

    /// Looks up the name of this Mac's Tailscale address.
    ///
    /// - Parameter address: This Mac's Tailscale IPv4 address.
    /// - Returns: The name, or nil when there is none that leads back to the address.
    public func find(for address: String) async -> String? {
        nil
    }
}
