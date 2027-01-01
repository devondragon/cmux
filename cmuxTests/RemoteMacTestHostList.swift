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
    enum Call: Equatable {
        case connect(RemoteMacID), disconnect(RemoteMacID)
        case open(String, RemoteMacID), openGroup(String, RemoteMacID)
    }

    var entries: [RemoteMacHosts.Entry]
    var pairingsAreUnreadable = false
    @ObservationIgnored let notices = RemoteMacNotices(alerts: RemoteMacTestAlerts())
    private(set) var calls: [Call] = []
    /// What pairing throws, or nil to wait until the attempt is canceled.
    @ObservationIgnored var pairingError: (any Error)?
    /// Opens a workspace. Without it, the host is away.
    @ObservationIgnored var openWorkspace: (@MainActor () async throws -> Void)?
    /// Opens a group. Without it, the host is away.
    @ObservationIgnored var openGroup: (
        @MainActor (_ progress: @MainActor (Int, Int) -> Void) async throws -> RemoteMacGroupOpening
    )?
    /// Yields when an attempt to pair starts, and again when it is canceled.
    @ObservationIgnored let attempts: AsyncStream<Void>
    @ObservationIgnored private let attempt: AsyncStream<Void>.Continuation

    /// What pairing was asked to do.
    private(set) var pairings: [String] = []
    /// How many searches run now, and how many there were.
    private(set) var runningSearches = 0
    private(set) var searches = 0
    @ObservationIgnored private var search: AsyncStream<RemoteMacFindings>.Continuation?

    init(_ entries: [RemoteMacHosts.Entry] = []) {
        self.entries = entries
        (attempts, attempt) = AsyncStream<Void>.makeStream()
    }

    func readHosts() async {}
    func connect(_ id: RemoteMacID) { calls.append(.connect(id)) }
    func disconnect(_ id: RemoteMacID) { calls.append(.disconnect(id)) }
    func open(workspaceID: String, on id: RemoteMacID, focus: Bool) async throws {
        calls.append(.open(workspaceID, id))
        guard let openWorkspace else { throw DeviceLinkError.notConnected }
        try await openWorkspace()
    }

    func openGroup(
        _ groupID: String, on id: RemoteMacID, progress: @escaping @MainActor (Int, Int) -> Void
    ) async throws -> RemoteMacGroupOpening {
        calls.append(.openGroup(groupID, id))
        guard let openGroup else { throw DeviceLinkError.notConnected }
        return try await openGroup(progress)
    }

    func setAddress(_ typed: String, for id: RemoteMacID) async throws {}
    func remove(_ id: RemoteMacID) async throws -> RemoteMacHosts.Removal { throw PairedMacStoreError.notSaved }

    func findHosts() -> AsyncStream<RemoteMacFindings> {
        let (findings, search) = AsyncStream<RemoteMacFindings>.makeStream()
        self.search = search
        searches += 1
        runningSearches += 1
        search.onTermination = { [weak self] _ in Task { @MainActor [weak self] in self?.runningSearches -= 1 } }
        return findings
    }

    /// Tells the latest search what there is.
    func find(_ hosts: RemoteMacFoundHost..., isLocalNetworkDenied: Bool = false) {
        search?.yield(RemoteMacFindings(hosts: hosts, isLocalNetworkDenied: isLocalNetworkDenied))
    }

    func pair(address: String, code: String) async throws -> PairedHost {
        pairings.append(address)
        attempt.yield()
        if let pairingError { throw pairingError }
        let (forever, end) = AsyncStream<Void>.makeStream()
        defer { end.finish() }
        for await _ in forever {}
        attempt.yield()
        throw CancellationError()
    }
}
