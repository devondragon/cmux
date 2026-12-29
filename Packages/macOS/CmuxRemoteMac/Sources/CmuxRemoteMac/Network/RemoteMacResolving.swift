import Network

/// Turns the host part of a ``RemoteMacAddress`` into numeric addresses.
///
/// The dialer takes one of these so that tests need no name service.
public protocol RemoteMacResolving: Sendable {
    /// Looks up the addresses of a host.
    ///
    /// The result is not filtered. Check each address with
    /// ``RemoteMacAddressRules/canDial(_:)`` before using it.
    ///
    /// - Parameter host: A host name or a numeric address.
    /// - Returns: The addresses, in the order to try them.
    /// - Throws: When the host has no address.
    func addresses(for host: String) async throws -> [NWEndpoint.Host]
}
