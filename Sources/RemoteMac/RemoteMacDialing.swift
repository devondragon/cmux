import CMUXMobileCore
import CmuxRemoteMac

/// Fork: what `RemoteMacHosts` needs from the dialer.
protocol RemoteMacDialing: Sendable {
    func transport(to host: PairedHost) -> any CmxByteTransport
    func startPairing(
        at address: RemoteMacAddress, code: PairingCode, name: String
    ) async throws -> RemoteMacPairingAttempt
    func unpair(from host: PairedHost) async throws
    func identify(_ candidate: RemoteMacCandidate) async throws -> RemoteMacID
}

extension RemoteMacDialer: RemoteMacDialing {}
