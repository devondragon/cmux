import CmuxRemoteMac
import Network

/// A name service that finds every host on this Mac, and remembers who was looked up.
actor RemoteMacTestResolver: RemoteMacResolving {
    /// One name for each dial.
    private(set) var names: [String] = []

    func addresses(for host: String) -> [NWEndpoint.Host] {
        names.append(host)
        return [.ipv4(.loopback)]
    }
}
