import Foundation
import Testing
@testable import CmuxRemoteMac

/// How both searches become one list.
@Suite struct RemoteMacFinderTests {
    private let local = FakeLocalSearch()
    private let macs = FakeMacs()
    private let clock = ManualClock()
    private let studio = FakeMacs.id()
    private let mini = FakeMacs.id()

    private func findings(tailscale: [String: String]? = nil) -> AsyncStream<RemoteMacFindings> {
        let peers = tailscale?.map { name, address in
            ["HostName": name, "OS": "macOS", "Online": true, "UserID": 7, "TailscaleIPs": [address]] as [String: Any]
        }
        let status = peers.map { peers in
            let keyed = Dictionary(uniqueKeysWithValues: peers.enumerated().map { ("key\($0.offset)", $0.element) })
            let status: [String: Any] = ["BackendState": "Running", "Self": ["UserID": 7], "Peer": keyed]
            return try! JSONSerialization.data(withJSONObject: status)
        }
        return RemoteMacFinder(
            local: local, tailscaleStatus: { status }, clock: clock, identify: { [macs] in try await macs.identify($0) }
        ).findings()
    }

    private func host(
        _ id: RemoteMacID, _ name: String, _ address: String, _ source: RemoteMacFoundHost.Source, showsCode: Bool
    ) -> RemoteMacFoundHost {
        RemoteMacFoundHost(
            id: id, name: name, address: RemoteMacAddress(host: address, port: 47611), source: source,
            showsCode: showsCode
        )
    }

    @Test func aMacFoundBothWaysIsOneRowWithItsTailscaleAddress() async throws {
        await macs.put(studio, at: "Studio.local", "100.64.0.1")
        let results = FirstValue(stream: findings(tailscale: ["studio-1": "100.64.0.1"]))
        _ = try await results.next { $0.hosts == [host(studio, "studio-1", "100.64.0.1", .tailscale, showsCode: false)] }
        local.announce("Studio")
        _ = try await results.next { $0.hosts == [host(studio, "studio-1", "100.64.0.1", .tailscale, showsCode: true)] }
        // Anyone on the local network can call it something else.
        local.send(.candidates([RemoteMacCandidate(
            name: "Mini", address: RemoteMacAddress(host: "Studio.local", port: 47611), source: .localNetwork
        )]))
        local.send(.isDenied(true))
        #expect(try await results.next { $0.isLocalNetworkDenied }.hosts.map(\.name) == ["studio-1"])
    }

    @Test func theTailscaleAddressReplacesTheLocalOneInPlace() async throws {
        await macs.put(studio, at: "Studio.local")
        await macs.put(mini, at: "Mini.local")
        let results = FirstValue(stream: findings(tailscale: ["studio-1": "100.64.0.1"]))
        local.announce("Studio")
        _ = try await results.next { $0.hosts.count == 1 }
        local.announce("Studio", "Mini")
        _ = try await results.next { $0.hosts.count == 2 }
        // dmux there allows connections over Tailscale only now.
        await macs.put(studio, at: "100.64.0.1")
        try await clock.waitForSleepers()
        clock.advance(by: .seconds(10))
        _ = try await results.next { $0.hosts == [
            host(studio, "studio-1", "100.64.0.1", .tailscale, showsCode: true),
            host(mini, "Mini", "Mini.local", .localNetwork, showsCode: true)
        ] }
    }

    @Test func aMacStaysWhenItsCodeIsGone() async throws {
        await macs.put(studio, at: "Studio.local")
        let results = FirstValue(stream: findings())
        local.announce("Studio")
        _ = try await results.next { $0.hosts.first?.showsCode == true }
        local.announce()
        _ = try await results.next { $0.hosts.map(\.showsCode) == [false] }
    }

    @Test func onlyAMacThatDidNotAnswerIsAskedAgain() async throws {
        await macs.put(studio, at: "Studio.local")
        await macs.putThisMac(at: "Air.local")
        let results = FirstValue(stream: findings())
        local.announce("Air", "Studio", "Mini")
        #expect(try await results.next { !$0.hosts.isEmpty }.hosts.map(\.id) == [studio])
        await macs.put(mini, at: "Mini.local")
        try await clock.waitForSleepers()
        clock.advance(by: .seconds(10))
        #expect(try await results.next { $0.hosts.count == 2 }.hosts.map(\.id) == [studio, mini])
        #expect(await macs.asked.filter { $0 != "Mini.local" }.sorted() == ["Air.local", "Studio.local"])
    }

    /// Any device on the local network can announce as many Macs as it likes.
    @Test func aFloodLeavesRoomForTailscaleAndEnds() async throws {
        let waves = (0..<6).map { wave in (0..<10).map { "mac\(wave)-\($0)" } }
        for name in waves.joined() { await macs.put(FakeMacs.id(), at: "\(name).local") }
        let results = FirstValue(stream: findings(tailscale: ["studio": "100.64.0.1"]))
        for wave in waves {
            local.send(.candidates(wave.map {
                RemoteMacCandidate(
                    name: $0, address: RemoteMacAddress(host: "\($0).local", port: 47611), source: .localNetwork
                )
            }))
        }
        _ = try await results.next { $0.hosts.count == 10 }
        await macs.put(studio, at: "100.64.0.1")
        try await clock.waitForSleepers()
        clock.advance(by: .seconds(10))
        let hosts = try await results.next { $0.hosts.contains { $0.id == studio } }.hosts
        #expect(hosts.count == 11)
        #expect(await macs.asked.filter { $0.hasSuffix(".local") }.count == 30)
    }

    @Test func aRefusalByMacOSIsReportedUntilItEnds() async throws {
        let results = FirstValue(stream: findings())
        local.send(.isDenied(true))
        _ = try await results.next { $0.isLocalNetworkDenied }
        local.send(.isDenied(false))
        _ = try await results.next { !$0.isLocalNetworkDenied }
    }

    @Test func theSearchEndsWithItsConsumer() async throws {
        let results = findings()
        let consumer = Task { for await _ in results {} }
        try await clock.waitForSleepers()
        consumer.cancel()
        _ = try await FirstValue(stream: local.ended).next()
    }

    @Test func namesAreCleaned() {
        let found = host(studio, "Stu\u{202E}dio\n", "studio.local", .localNetwork, showsCode: false)
        #expect(found.name == RemoteMacProfile(name: "Stu\u{202E}dio\n", instanceTag: "").name)
        #expect(!found.name.contains("\u{202E}"))
    }
}
