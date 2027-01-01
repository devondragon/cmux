import Observation
@testable import CmuxSettingsUI

/// The app's side of the Remote Macs page. Records the calls it gets.
@MainActor
@Observable
final class FakePairingHost {
    var offer = RemoteMacsPairingOffer.unavailable("")
    /// Makes ``RemoteMacsSettingsActions/startPairing`` wait for ``releaseStart()``.
    var holdsStart = false
    var copied: [RemoteMacsPairingCode] = []
    var announced: [String] = []
    /// What the page shows. Every change is sent to it.
    var snapshot = RemoteMacsSettingsSnapshot(isAllowed: true, hostName: "studio.local") {
        didSet { snapshots?.yield(snapshot) }
    }
    private(set) var log: [String] = []
    private(set) var nameStreamsEnded = 0

    var starts: Int { log.count { $0 == "start" } }
    var cancels: Int { log.count { $0 == "cancel" } }

    @ObservationIgnored private var snapshots: AsyncStream<RemoteMacsSettingsSnapshot>.Continuation?
    @ObservationIgnored private var names: AsyncStream<String>.Continuation?
    @ObservationIgnored private var heldStart: CheckedContinuation<Void, Never>?

    var actions: RemoteMacsSettingsActions {
        RemoteMacsSettingsActions(
            updates: { self.sendSnapshots() },
            setKeepsAwake: { self.snapshot.keepsAwake = $0 },
            startPairing: { await self.start() },
            cancelPairing: { self.log.append("cancel") },
            pairedNames: { self.subscribe() },
            dismissNotice: { id in self.snapshot.hostNotices.removeAll { $0.id == id } }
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

    private func sendSnapshots() -> AsyncStream<RemoteMacsSettingsSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: RemoteMacsSettingsSnapshot.self)
        continuation.yield(snapshot)
        snapshots = continuation
        return stream
    }

    private func subscribe() -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        continuation.onTermination = { _ in Task { @MainActor in self.nameStreamsEnded += 1 } }
        names = continuation
        return stream
    }
}
