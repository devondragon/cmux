/// A Mac that answered at an address and that this one could pair with.
///
/// Only ``id`` is proven. The name is a claim, and being found grants nothing.
public struct RemoteMacFoundHost: Identifiable, Equatable, Sendable {
    /// Where a Mac was found.
    public enum Source: Equatable, Sendable {
        /// It announced itself on the local network.
        case localNetwork
        /// It is in this Mac's Tailscale network.
        case tailscale
    }

    /// The identity of the key that the Mac proved.
    public let id: RemoteMacID
    /// What the Mac is called, safe to show. With both kinds of address, this is its name on Tailscale.
    public let name: String
    /// Where to reach it. With both kinds of address, this is the one on Tailscale.
    public let address: RemoteMacAddress
    /// What kind of address it is.
    public let source: Source
    /// Whether the Mac is announcing that it shows a code. Over Tailscale alone this isn't known.
    public internal(set) var showsCode: Bool

    /// Makes a found host.
    ///
    /// - Parameters:
    ///   - id: The identity of the key that the Mac proved.
    ///   - name: What the Mac is called. It is cleaned like the name in a ``RemoteMacProfile``.
    ///   - address: Where to reach it.
    ///   - source: What kind of address it is.
    ///   - showsCode: Whether the Mac is announcing that it shows a code.
    public init(id: RemoteMacID, name: String, address: RemoteMacAddress, source: Source, showsCode: Bool) {
        self.id = id
        self.name = RemoteMacProfile.cleanedName(name)
        self.address = address
        self.source = source
        self.showsCode = showsCode
    }
}
