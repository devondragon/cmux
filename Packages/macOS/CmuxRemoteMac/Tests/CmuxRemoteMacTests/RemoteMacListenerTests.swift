import CMUXMobileCore
import CryptoKit
import Foundation
import Network
import Testing
@testable import CmuxRemoteMac

/// When a host listens, and what stopping it ends.
@Suite struct RemoteMacListenerTests {
    private let laptop = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())

    @Test func portInUseIsReported() async throws {
        let first = AdmissionHost()
        let port = try await first.start()
        let second = AdmissionHost()
        let states = await second.listener.states()
        #expect(try await FirstValue(stream: states).next() == .stopped)
        await second.listener.start(port: port.rawValue)
        #expect(try await FirstValue(stream: states).next() == .portInUse(port.rawValue))
        // It waits for a new start instead of trying again by itself.
        #expect(second.clock.sleeperCount == 0)

        // A listener that asks for a stream later still learns the current state.
        #expect(try await FirstValue(stream: await second.listener.states()).next() == .portInUse(port.rawValue))
        // With 0 macOS picks a port, and the state names it.
        await second.listener.start(port: 0)
        let listening = try await FirstValue(stream: states).next()
        guard case let .listening(other) = listening else {
            Issue.record("Expected a listener, got \(listening)")
            return
        }
        #expect(other != 0 && other != port.rawValue)
        await second.tearDown()
        await first.tearDown()
    }

    /// macOS frees the port a moment after a listener is canceled. Settings can turn off and on faster.
    @Test func restartsAtOnceOnTheSamePort() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        try await host.admit(laptop)
        let transport = dialer.transport(to: host.paired(at: port))
        try await connect(transport)

        let states = await host.listener.states()
        await host.listener.stop()
        await host.listener.start(port: port.rawValue)
        var seen: [RemoteMacListenerState] = []
        for _ in 0..<3 { seen.append(try await FirstValue(stream: states).next()) }
        #expect(seen == [.listening(port: port.rawValue), .stopped, .listening(port: port.rawValue)])

        let next = dialer.transport(to: host.paired(at: port))
        try await connect(next)
        await next.close()
        await transport.close()
        await host.tearDown()
    }

    @Test func stopEndsHandshakesButNotServedConnections() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        try await host.admit(laptop)
        let served = dialer.transport(to: host.paired(at: port))
        try await connect(served)
        #expect(try await echo(over: served))
        let silent = LoopbackConnection(to: port, using: .tcp)
        try await Deadline().run { try await host.clock.waitForSleepers() }

        await host.listener.stop()
        await #expect(throws: LoopbackConnection.Ended.self) { try await silent.receive() }
        #expect(host.clock.sleeperCount == 0)
        #expect(try await echo(over: served))
        await #expect(throws: RemoteMacConnectionError.unreachable) {
            try await connect(dialer.transport(to: host.paired(at: port)))
        }
        await served.close()
        await host.tearDown()
    }

    @Test func aFailedListenerTriesAgainAfterFiveSeconds() async throws {
        // An address that this Mac doesn't have.
        let host = AdmissionHost(address: "192.0.2.1")
        let states = await host.listener.states()
        await host.listener.start(port: 0)
        _ = try await FirstValue(stream: states).next {
            if case .failed = $0 { true } else { false }
        }
        try await Deadline().run { try await host.clock.waitForSleepers() }
        host.clock.advance(by: .seconds(4))
        #expect(host.clock.sleeperCount == 1)
        host.clock.advance(by: .seconds(1))
        #expect(host.clock.sleeperCount == 0)
        // Failing again starts the next wait.
        try await Deadline().run { try await host.clock.waitForSleepers() }

        await host.listener.stop()
        #expect(host.clock.sleeperCount == 0)
        #expect(try await FirstValue(stream: states).next { $0 == .stopped } == .stopped)
        await host.tearDown()
    }

    private var dialer: RemoteMacDialer {
        RemoteMacDialer(
            identity: laptop, rules: RemoteMacAddressRules(allowsLoopback: true), resolver: SystemResolver(),
            clock: ManualClock(), isAllowed: { true }
        )
    }

    private func connect(_ transport: any CmxByteTransport) async throws {
        try await Deadline().run { try await transport.connect() }
    }

    private func echo(over transport: any CmxByteTransport) async throws -> Bool {
        let bytes = Data("ping".utf8)
        return try await Deadline().run {
            try await transport.send(bytes)
            return try await transport.receive() == bytes
        }
    }
}
