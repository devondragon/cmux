import CmuxCloud
import CmuxRemoteMac
import Foundation
import Observation

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Paired hosts that exist only on paper, for what the Connect window does with them.
@MainActor
@Observable
final class RemoteMacTestHostList: RemoteMacHostList {
    enum Call: Equatable { case connect(RemoteMacID), disconnect(RemoteMacID) }

    var entries: [RemoteMacHosts.Entry]
    var pairingsAreUnreadable = false
    @ObservationIgnored let notices = RemoteMacNotices(alerts: RemoteMacTestAlerts())
    private(set) var calls: [Call] = []
    /// What pairing throws, or nil to wait until the attempt is canceled.
    @ObservationIgnored var pairingError: (any Error)?
    /// Yields when an attempt to pair starts, and again when it is canceled.
    @ObservationIgnored let attempts: AsyncStream<Void>
    @ObservationIgnored private let attempt: AsyncStream<Void>.Continuation

    init(_ entries: [RemoteMacHosts.Entry] = []) {
        self.entries = entries
        (attempts, attempt) = AsyncStream<Void>.makeStream()
    }

    func readHosts() async {}
    func connect(_ id: RemoteMacID) { calls.append(.connect(id)) }
    func disconnect(_ id: RemoteMacID) { calls.append(.disconnect(id)) }
    func open(workspaceID: String, on id: RemoteMacID, focus: Bool) async throws { throw DeviceLinkError.notConnected }
    func openGroup(
        _ groupID: String, on id: RemoteMacID, progress: @escaping @MainActor (Int, Int) -> Void
    ) async throws -> RemoteMacGroupOpening { throw DeviceLinkError.notConnected }
    func setAddress(_ typed: String, for id: RemoteMacID) async throws {}
    func remove(_ id: RemoteMacID) async throws -> RemoteMacHosts.Removal { throw PairedMacStoreError.notSaved }

    func pair(address: String, code: String) async throws -> PairedHost {
        attempt.yield()
        if let pairingError { throw pairingError }
        let (forever, end) = AsyncStream<Void>.makeStream()
        defer { end.finish() }
        for await _ in forever {}
        attempt.yield()
        throw CancellationError()
    }
}
