import CMUXMobileCore
import CmuxRemoteMac

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// A dialer whose host always accepts the code, but only when the test says so. Like a host that has
/// answered already, it doesn't care that the caller has canceled in the meantime.
actor RemoteMacTestDialer: RemoteMacDialing {
    private let host: PairedHost
    private let canUnpair: Bool
    /// The hosts that were asked to forget this Mac.
    private(set) var unpaired: [RemoteMacID] = []
    private var pairing: CheckedContinuation<Void, Never>?
    private var unpairing: CheckedContinuation<Void, Never>?
    private var observers: [CheckedContinuation<Void, Never>] = []

    init(host: PairedHost, canUnpair: Bool) {
        self.host = host
        self.canUnpair = canUnpair
    }

    nonisolated func transport(to host: PairedHost) -> any CmxByteTransport {
        MemoryByteTransport.pair().laptop
    }

    func pair(at address: RemoteMacAddress, code: PairingCode, name: String) async throws -> PairedHost {
        await withCheckedContinuation {
            pairing = $0
            notify()
        }
        return host
    }

    func unpair(from host: PairedHost) async throws {
        unpaired.append(host.id)
        await withCheckedContinuation {
            unpairing = $0
            notify()
        }
        // As the real one does in a canceled task.
        try Task.checkCancellation()
        if !canUnpair { throw RemoteMacConnectionError.unreachable }
    }

    func waitForPairing() async {
        while pairing == nil { await withCheckedContinuation { observers.append($0) } }
    }

    func waitForUnpairing() async {
        while unpairing == nil { await withCheckedContinuation { observers.append($0) } }
    }

    func answerPairing() {
        pairing?.resume()
        pairing = nil
    }

    func answerUnpairing() {
        unpairing?.resume()
        unpairing = nil
    }

    private func notify() {
        for observer in observers { observer.resume() }
        observers = []
    }
}
