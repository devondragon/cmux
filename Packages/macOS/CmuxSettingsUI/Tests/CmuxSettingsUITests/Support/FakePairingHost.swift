import Observation
@testable import CmuxSettingsUI

/// The app's side of the Pair sheet. Records the calls it gets.
@MainActor
@Observable
final class FakePairingHost {
    var offer = RemoteMacsPairingOffer.unavailable("")
    /// Makes ``RemoteMacsSettingsActions/startPairing`` wait for ``releaseStart()``.
    var holdsStart = false
    var copied: [RemoteMacsPairingCode] = []
    private(set) var log: [String] = []
    private(set) var nameStreamsEnded = 0

    var starts: Int { log.count { $0 == "start" } }
    var cancels: Int { log.count { $0 == "cancel" } }

    @ObservationIgnored private var names: AsyncStream<String>.Continuation?
    @ObservationIgnored private var heldStart: CheckedContinuation<Void, Never>?

    var actions: RemoteMacsSettingsActions {
        RemoteMacsSettingsActions(
            startPairing: { await self.start() },
            cancelPairing: { self.log.append("cancel") },
            pairedNames: { self.subscribe() }
        )
    }

    func pair(_ name: String) { names?.yield(name) }

    func releaseStart() {
        heldStart?.resume()
        heldStart = nil
    }

    private func start() async -> RemoteMacsPairingOffer {
        log.append("start")
        if holdsStart { await withCheckedContinuation { heldStart = $0 } }
        log.append("started")
        return offer
    }

    private func subscribe() -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        continuation.onTermination = { _ in Task { @MainActor in self.nameStreamsEnded += 1 } }
        names = continuation
        return stream
    }
}
