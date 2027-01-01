import CMUXMobileCore
import CmuxRemoteMac

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// A dialer whose host accepts the code, but answers only when the test says so, or loses the connection.
actor RemoteMacTestDialer: RemoteMacDialing {
    private let host: PairedHost
    private let answersPairing: Bool
    private let answersAtOnce: Bool
    /// Between proving the host's key and telling the caller. From here on the host may save the pairing.
    let dialGate = RemoteMacTestGate()
    private var holdsDials = true
    /// How often pairing dialed.
    private(set) var dials = 0
    private let canUnpair: Bool
    /// The hosts that were asked to forget this Mac.
    private(set) var unpaired: [RemoteMacID] = []
    private var pairing: CheckedContinuation<Void, Never>?
    private var unpairing: CheckedContinuation<Void, Never>?
    private var observers: [CheckedContinuation<Void, Never>] = []

    init(host: PairedHost, answersPairing: Bool = true, answersAtOnce: Bool = false, canUnpair: Bool) {
        self.host = host
        self.answersPairing = answersPairing
        self.answersAtOnce = answersAtOnce
        self.canUnpair = canUnpair
    }

    nonisolated func transport(to host: PairedHost) -> any CmxByteTransport {
        MemoryByteTransport.pair().laptop
    }

    func startPairing(
        at address: RemoteMacAddress, code: PairingCode, name: String
    ) async throws -> RemoteMacPairingAttempt {
        try Task.checkCancellation()
        dials += 1
        if holdsDials { await dialGate.pass() }
        return RemoteMacPairingAttempt(host: host.id, answer: Task { await answer() })
    }

    /// Leaves only the dials at the gate that are there already.
    func letLaterDialsThrough() { holdsDials = false }

    private func answer() async -> RemoteMacPairingAttempt.Answer {
        if !answersAtOnce {
            await withCheckedContinuation {
                pairing = $0
                notify()
            }
        }
        return answersPairing ? .paired(host) : .unknown
    }

    func identify(_ candidate: RemoteMacCandidate) async throws -> RemoteMacID { host.id }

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
