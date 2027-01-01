import Foundation
import Testing
@testable import CmuxRemoteMac

/// The real Bonjour, under a service type of its own.
///
/// macOS can ask whoever runs this for access to the local network, so it runs only on request:
/// `REMOTE_MAC_LOCAL_NETWORK_TEST=1 swift test --filter RemoteMacLocalNetworkTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["REMOTE_MAC_LOCAL_NETWORK_TEST"] == "1"))
struct RemoteMacLocalNetworkTests {
    @Test func anAnnouncementIsFoundUntilItEnds() async throws {
        let type = "_dmux-test\(Int.random(in: 1000...9999))._tcp"
        let address = RemoteMacAddress(host: "nobody.local", port: 5000)
        let service = try #require(RemoteMacPairingService(name: "dmux test", address: address))
        let events = FirstValue(stream: RemoteMacLocalSearch(type: type).events())
        #expect(try await events.next() == .isDenied(false))
        let announcement = Task { await RemoteMacAnnouncer(type: type).announce(service) }
        let candidate = RemoteMacCandidate(name: "dmux test", address: address, source: .localNetwork)
        _ = try await events.next { $0 == .candidates([candidate]) }
        announcement.cancel()
        _ = try await events.next { $0 == .candidates([]) }
    }
}
