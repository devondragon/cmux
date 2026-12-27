import CMUXMobileCore
import CmuxRemoteMac

/// Fork: what `RemoteMacHosts` needs from the dialer.
protocol RemoteMacDialing: Sendable {
    func transport(to host: PairedHost) -> any CmxByteTransport
    func pair(at address: RemoteMacAddress, code: PairingCode, name: String) async throws -> PairedHost
    func unpair(from host: PairedHost) async throws
}

extension RemoteMacDialer: RemoteMacDialing {}
