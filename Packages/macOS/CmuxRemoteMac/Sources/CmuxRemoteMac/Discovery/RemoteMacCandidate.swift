/// An address where a Mac with dmux might be. Nothing about it is proven.
public struct RemoteMacCandidate: Equatable, Sendable {
    /// What the Mac is said to be called.
    public let name: String
    /// Where to ask it for its key.
    public let address: RemoteMacAddress
    /// Where the address comes from.
    public let source: RemoteMacFoundHost.Source

    /// Makes a candidate.
    ///
    /// - Parameters:
    ///   - name: What the Mac is said to be called.
    ///   - address: Where to ask it for its key.
    ///   - source: Where the address comes from.
    public init(name: String, address: RemoteMacAddress, source: RemoteMacFoundHost.Source) {
        self.name = name
        self.address = address
        self.source = source
    }
}
