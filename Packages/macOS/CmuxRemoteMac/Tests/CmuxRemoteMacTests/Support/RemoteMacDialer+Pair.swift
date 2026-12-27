@testable import CmuxRemoteMac

extension RemoteMacDialer {
    /// Pairs, and throws whatever else came of it.
    func pair(at address: RemoteMacAddress, code: PairingCode, name: String) async throws -> PairedHost {
        switch try await startPairing(at: address, code: code, name: name).answer.value {
        case .paired(let host): return host
        case .refused(let error): throw error
        case .unknown: throw RemoteMacConnectionError.unreachable
        }
    }
}
