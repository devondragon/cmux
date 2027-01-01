import Foundation
import Testing
@testable import CmuxRemoteMac

/// Which devices in a Tailscale network are the user's own Macs.
@Suite struct RemoteMacTailscalePeersTests {
    private let studio: [String: Any] = [
        "HostName": "Studio", "DNSName": "studio.tail1234.ts.net.", "OS": "macOS", "Online": true, "UserID": 7,
        "TailscaleIPs": ["fd7a:115c:a1e0::2", "100.101.102.103"]
    ]

    private func names(
        _ peers: [String: Any]..., own: [String: Any] = ["UserID": 7], state: String = "Running"
    ) throws -> [String] { try candidates(peers, own: own, state: state).map(\.name) }

    private func candidates(
        _ peers: [[String: Any]], own: [String: Any] = ["UserID": 7], state: String = "Running"
    ) throws -> [RemoteMacCandidate] {
        let keyed = Dictionary(uniqueKeysWithValues: peers.enumerated().map { ("key\($0.offset)", $0.element) })
        let status: [String: Any] = ["BackendState": state, "Self": own, "Peer": keyed]
        return RemoteMacTailscalePeers(statusJSON: try JSONSerialization.data(withJSONObject: status)).candidates
    }

    @Test func usesTheIPv4AddressAndTheDefaultPort() throws {
        #expect(try candidates([studio]) == [RemoteMacCandidate(
            name: "Studio", address: RemoteMacAddress(host: "100.101.102.103", port: 47611), source: .tailscale
        )])
    }

    @Test func otherDevicesAreLeftOut() throws {
        func changed(_ key: String, _ value: Any?) -> [String: Any] {
            var device = studio
            device[key] = value
            return device
        }
        #expect(try names(
            changed("OS", "iOS"), changed("Online", false), changed("UserID", 8), changed("Tags", ["tag:server"]),
            changed("TailscaleIPs", ["fd7a:115c:a1e0::2"]), changed("TailscaleIPs", nil), changed("UserID", nil),
            changed("Online", nil)
        ) == [])
        // Every device with tags has the same user ID, whoever set it up.
        #expect(try names(studio, own: ["UserID": 7, "Tags": ["tag:server"]]) == [])
        #expect(try names(studio, own: [:]) == [])
    }

    @Test func aDeviceWithoutAHostNameGoesByItsNetworkName() throws {
        var device = studio
        device["HostName"] = ""
        #expect(try names(device, studio) == ["Studio", "studio"])
    }

    @Test func withoutAUsableStatusThereAreNone() throws {
        #expect(try names(studio, state: "Stopped") == [])
        for text in ["", "The Tailscale GUI failed to start", "[]", #"{"BackendState":"Running"}"#] {
            #expect(RemoteMacTailscalePeers(statusJSON: Data(text.utf8)).candidates == [])
        }
        let alone = #"{"BackendState":"Running","Self":{"UserID":7},"Peer":null}"#
        #expect(RemoteMacTailscalePeers(statusJSON: Data(alone.utf8)).candidates == [])
    }
}
