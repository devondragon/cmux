import Network

/// Finds the name that other Macs can type instead of this Mac's Tailscale address.
///
/// Tailscale's name service, MagicDNS, knows a name such as `studio.tail1234.ts.net` for each
/// device. It usually answers the short form, `studio`, too. Neither has to work: MagicDNS can be
/// off, and the short form can be another device on the local network. So a name counts only when
/// looking it up on this Mac gives the address it was found for.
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
    /// This asks the Mac's name server for the name of the address, and then for the addresses of
    /// that name. It can take many seconds when the server doesn't answer. Canceling the task
    /// skips the lookups that haven't started.
    ///
    /// - Parameter address: This Mac's Tailscale IPv4 address.
    /// - Returns: The short name if it leads back to the address, or else the full name if that
    ///   does, or else nil. ``RemoteMacAddress/init(typed:)`` accepts the name.
    public func find(for address: String) async -> String? {
        guard let address = IPv4Address(address), var full = await resolver.name(for: address) else { return nil }
        if full.hasSuffix(".") { full.removeLast() }
        let short = String(full.prefix { $0 != "." })
        for name in short == full ? [full] : [short, full] where canBeTyped(name) {
            guard !Task.isCancelled else { return nil }
            if await leads(name, to: address) { return name }
        }
        return nil
    }

    /// Whether the other Mac reads the text as this name, and not as a name with a port or as a
    /// numeric address.
    private func canBeTyped(_ name: String) -> Bool {
        RemoteMacAddress(typed: name)?.host == name && IPv4Address(name) == nil
    }

    private func leads(_ name: String, to address: IPv4Address) async -> Bool {
        let found = try? await resolver.addresses(for: name)
        return found?.contains { if case .ipv4(let ipv4) = $0 { ipv4.rawValue == address.rawValue } else { false } } ?? false
    }
}
