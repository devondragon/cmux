import Foundation
import Network

/// The user's own Macs in a Tailscale network, from the answer of `tailscale status --json`.
struct RemoteMacTailscalePeers {
    private struct Status: Decodable {
        let backendState: String
        let own: Device
        let peers: [String: Device]?

        enum CodingKeys: String, CodingKey {
            case backendState = "BackendState", own = "Self", peers = "Peer"
        }
    }

    private struct Device: Decodable {
        let hostName: String?
        let dnsName: String?
        let system: String?
        let isOnline: Bool?
        let user: Int64?
        let addresses: [String]?
        let tags: [String]?

        enum CodingKeys: String, CodingKey {
            case hostName = "HostName", dnsName = "DNSName", system = "OS", isOnline = "Online", user = "UserID"
            case addresses = "TailscaleIPs", tags = "Tags"
        }

        /// The login that the device belongs to. A device with tags belongs to the network instead, and
        /// all of those share one user ID.
        var owner: Int64? { tags?.isEmpty ?? true ? user : nil }

        var name: String {
            if let hostName, !hostName.isEmpty { return hostName }
            return String(dnsName?.prefix { $0 != "." } ?? "")
        }
    }

    /// The Macs that are online and belong to the same login as this one, by name.
    let candidates: [RemoteMacCandidate]

    /// Reads the status. Anything that can't be read, and a Tailscale that isn't running, has no Macs.
    init(statusJSON: Data) {
        guard let status = try? JSONDecoder().decode(Status.self, from: statusJSON), status.backendState == "Running",
              let owner = status.own.owner else {
            candidates = []
            return
        }
        candidates = (status.peers ?? [:]).values
            .filter { $0.system == "macOS" && $0.isOnline == true && $0.owner == owner }
            .compactMap { device in
                guard let address = device.addresses?.first(where: { IPv4Address($0) != nil }) else { return nil }
                return RemoteMacCandidate(
                    name: device.name, address: RemoteMacAddress(host: address, port: RemoteMacAddress.defaultPort),
                    source: .tailscale
                )
            }
            .sorted { ($0.name, $0.address.host) < ($1.name, $1.address.host) }
    }
}
