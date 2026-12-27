import Network

/// How many connections may be unfinished at once, so silent devices can't keep a paired Mac out.
///
/// One device can use several IPv6 addresses and so take more than its share, which the spec accepts.
struct RemoteMacHandshakeLimits: Sendable {
    var perAddress = 2
    var total = 8

    /// Whether one more connection may start.
    ///
    /// - Parameters:
    ///   - peer: The address of the new connection.
    ///   - open: The addresses of the unfinished connections, once for each.
    func allow(_ peer: NWEndpoint.Host, during open: [NWEndpoint.Host]) -> Bool {
        open.count < total && open.count(where: { $0 == peer }) < perAddress
    }
}
