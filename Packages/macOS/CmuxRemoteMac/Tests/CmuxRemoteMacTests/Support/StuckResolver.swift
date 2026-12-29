import CmuxRemoteMac
import Network

/// A name service that answers only when told to and, like the system's, ignores cancellation.
actor StuckResolver: RemoteMacResolving {
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func addresses(for host: String) async -> [NWEndpoint.Host] {
        await withCheckedContinuation { waiting.append($0) }
        return [.ipv4(.loopback)]
    }

    func finish() {
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}
