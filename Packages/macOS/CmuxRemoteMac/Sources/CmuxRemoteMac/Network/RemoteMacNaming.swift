import Network

/// Turns numeric addresses into names, and back.
///
/// ``RemoteMacTailscaleName`` takes one of these so that tests need no name service.
public protocol RemoteMacNaming: RemoteMacResolving {
    /// Looks up the name of an address.
    ///
    /// The answer is whatever the name server says. Look the name up with
    /// ``RemoteMacResolving/addresses(for:)`` before trusting that it leads back.
    ///
    /// - Parameter address: A numeric address.
    /// - Returns: The name, or nil when the address has none.
    func name(for address: IPv4Address) async -> String?
}
