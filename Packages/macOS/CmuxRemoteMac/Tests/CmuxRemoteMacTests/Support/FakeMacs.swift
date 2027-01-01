@testable import CmuxRemoteMac
import CryptoKit

/// The Macs that answer at some addresses. Nobody answers at any other one.
actor FakeMacs {
    private var ids: [String: RemoteMacID] = [:]
    private var own: Set<String> = []
    /// Every address that was asked, in order.
    private(set) var asked: [String] = []

    static func id() -> RemoteMacID { RemoteMacID(publicKey: P256.Signing.PrivateKey().publicKey) }

    func put(_ id: RemoteMacID, at hosts: String...) { for host in hosts { ids[host] = id } }
    func putThisMac(at host: String) { own.insert(host) }

    func identify(_ candidate: RemoteMacCandidate) throws -> RemoteMacID {
        let address = candidate.address
        asked.append(address.host)
        if own.contains(address.host) { throw RemoteMacConnectionError.thisMac }
        guard let id = ids[address.host] else { throw RemoteMacConnectionError.unreachable }
        return id
    }
}
