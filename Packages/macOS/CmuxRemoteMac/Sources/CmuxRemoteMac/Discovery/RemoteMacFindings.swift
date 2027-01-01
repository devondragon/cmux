/// What a search has found so far.
public struct RemoteMacFindings: Equatable, Sendable {
    /// How many Macs can be listed from the local network, where any device can announce as many as it
    /// likes. The Macs on Tailscale are the user's own, so they don't count and always have a place.
    static let maximumLocalHosts = 10

    /// The Macs in the order in which they were found. None of them goes away during a search.
    public private(set) var hosts: [RemoteMacFoundHost]
    /// Whether macOS doesn't let the app look at the local network.
    public internal(set) var isLocalNetworkDenied: Bool

    /// Makes findings. Without arguments there are none.
    ///
    /// - Parameters:
    ///   - hosts: The Macs in the order in which they were found.
    ///   - isLocalNetworkDenied: Whether macOS doesn't let the app look at the local network.
    public init(hosts: [RemoteMacFoundHost] = [], isLocalNetworkDenied: Bool = false) {
        self.hosts = hosts
        self.isLocalNetworkDenied = isLocalNetworkDenied
    }

    /// Adds a Mac that proved its key. One that is known already keeps its place.
    mutating func add(_ id: RemoteMacID, from candidate: RemoteMacCandidate) {
        guard let index = hosts.firstIndex(where: { $0.id == id }) else {
            guard candidate.source == .tailscale
                || hosts.count(where: { $0.source == .localNetwork }) < Self.maximumLocalHosts else { return }
            hosts.append(RemoteMacFoundHost(
                id: id, name: candidate.name, address: candidate.address, source: candidate.source, showsCode: false
            ))
            return
        }
        // Tailscale's address works from any network, and only Tailscale's name can be trusted: anyone on
        // the local network can announce another name for this Mac.
        guard candidate.source == .tailscale else { return }
        hosts[index] = RemoteMacFoundHost(
            id: id, name: candidate.name, address: candidate.address, source: .tailscale,
            showsCode: hosts[index].showsCode
        )
    }

    /// Notes which Macs are showing a code now.
    mutating func showCodes(of ids: Set<RemoteMacID>) {
        for index in hosts.indices { hosts[index].showsCode = ids.contains(hosts[index].id) }
    }
}
