/// Looks for Macs that announce themselves on the local network.
///
/// The finder takes one of these so that tests don't search the real network.
public protocol RemoteMacLocalSearching: Sendable {
    /// Searches until the stream has no consumer any more.
    ///
    /// - Returns: What changes from now on.
    func events() -> AsyncStream<RemoteMacLocalSearchEvent>
}
