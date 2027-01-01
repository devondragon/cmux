import Foundation
import Network
import Testing
@testable import CmuxRemoteMac

/// What a host announces while it shows a code.
@Suite struct RemoteMacPairingServiceTests {
    @Test(arguments: [47611, 5000] as [UInt16])
    func isReadBack(port: UInt16) throws {
        let address = RemoteMacAddress(host: "Studio.local", port: port)
        let service = try #require(RemoteMacPairingService(name: "Studio", address: address))
        let read = try #require(RemoteMacPairingService(name: "Studio (2)", record: service.record))
        #expect(read.address == RemoteMacAddress(host: "studio.local", port: port))
        #expect(read.name == "Studio (2)")
    }

    @Test func longNamesAreCutBetweenCharacters() throws {
        let address = RemoteMacAddress(host: "studio.local", port: 47611)
        let service = try #require(RemoteMacPairingService(name: String(repeating: "é", count: 40), address: address))
        #expect(service.name == String(repeating: "é", count: 31))
    }

    @Test(arguments: ["studio.example.com", "192.168.1.2", "local", ""])
    func onlyALocalNameCounts(host: String) {
        #expect(RemoteMacPairingService(name: "Studio", address: RemoteMacAddress(host: host, port: 47611)) == nil)
        #expect(RemoteMacPairingService(name: "Studio", record: NWTXTRecord(["address": host])) == nil)
        #expect(RemoteMacPairingService(name: "Studio", record: NWTXTRecord()) == nil)
    }
}
