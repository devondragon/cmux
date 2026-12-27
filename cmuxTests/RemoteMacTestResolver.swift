import CmuxRemoteMac
import Network

/// A name service that finds every host on this Mac, and remembers who was looked up. It can be
/// told to keep everyone waiting.
actor RemoteMacTestResolver: RemoteMacResolving {
    /// One name for each dial.
    private(set) var names: [String] = []
    private var isHeld = false
    private var heldLookups: [CheckedContinuation<Void, Never>] = []
    private var observers: [CheckedContinuation<Void, Never>] = []

    /// Waits until this many lookups have started since the beginning.
    func waitForLookups(_ count: Int) async {
        while names.count < count { await withCheckedContinuation { observers.append($0) } }
    }

    func hold() {
        isHeld = true
    }

    func release() {
        isHeld = false
        for lookup in heldLookups { lookup.resume() }
        heldLookups = []
    }

    func addresses(for host: String) async -> [NWEndpoint.Host] {
        names.append(host)
        for observer in observers { observer.resume() }
        observers = []
        if isHeld { await withCheckedContinuation { heldLookups.append($0) } }
        return [.ipv4(.loopback)]
    }
}
