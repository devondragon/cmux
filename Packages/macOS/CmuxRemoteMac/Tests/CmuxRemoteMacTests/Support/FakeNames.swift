import CmuxRemoteMac
import Foundation
import Network

/// A name service that knows one name for every address, and the addresses of some names.
actor FakeNames: RemoteMacNaming {
    private let name: String?
    private let hosts: [String: [NWEndpoint.Host]]
    /// Every question, in order.
    private(set) var questions: [String] = []

    init(name: String?, hosts: [String: [NWEndpoint.Host]] = [:]) {
        self.name = name
        self.hosts = hosts
    }

    func name(for address: IPv4Address) -> String? {
        questions.append("\(address)")
        return name
    }

    func addresses(for host: String) throws -> [NWEndpoint.Host] {
        questions.append(host)
        guard let addresses = hosts[host] else { throw URLError(.cannotFindHost) }
        return addresses
    }
}
