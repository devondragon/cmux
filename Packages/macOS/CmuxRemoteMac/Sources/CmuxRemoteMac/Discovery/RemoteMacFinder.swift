import Foundation

/// Finds the Macs that this one could pair with, on the local network and over Tailscale.
///
/// Both kinds of search give only candidates. Each of them is asked to prove its key, so a Mac that
/// is found both ways is listed once.
///
/// ```swift
/// let finder = RemoteMacFinder(tailscaleStatus: { await status() }, identify: { try await dialer.identify($0) })
/// for await findings in finder.findings() { show(findings.hosts) }
/// ```
public struct RemoteMacFinder: Sendable {
    private let local: any RemoteMacLocalSearching
    private let tailscaleStatus: @Sendable () async -> Data?
    private let clock: any Clock<Duration>
    private let identify: @Sendable (RemoteMacCandidate) async throws -> RemoteMacID

    /// Makes a finder that doesn't search yet.
    ///
    /// - Parameters:
    ///   - local: Searches the local network.
    ///   - tailscaleStatus: The output of `tailscale status --json`, or nil when there is none.
    ///   - clock: Measures the time until the next look.
    ///   - identify: Asks the Mac at a candidate's address to prove its key. It throws
    ///     ``RemoteMacConnectionError/thisMac`` for this Mac.
    public init(
        local: any RemoteMacLocalSearching = RemoteMacLocalSearch(),
        tailscaleStatus: @escaping @Sendable () async -> Data?,
        clock: any Clock<Duration> = ContinuousClock(),
        identify: @escaping @Sendable (RemoteMacCandidate) async throws -> RemoteMacID
    ) {
        self.local = local
        self.tailscaleStatus = tailscaleStatus
        self.clock = clock
        self.identify = identify
    }

    /// Searches until the stream has no consumer any more.
    ///
    /// - Returns: Everything found so far, after every change.
    public func findings() -> AsyncStream<RemoteMacFindings> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let search = RemoteMacSearch(identify: identify) { continuation.yield($0) }
            let task = Task { [local, tailscaleStatus, clock] in
                await search.run(local: local, tailscaleStatus: tailscaleStatus, clock: clock)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
