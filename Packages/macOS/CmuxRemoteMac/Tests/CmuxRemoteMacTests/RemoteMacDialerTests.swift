import CMUXMobileCore
import CmuxMobileTransport
import CryptoKit
import Foundation
import Network
import Testing
@testable import CmuxRemoteMac

/// Where a laptop dials, and how long it waits.
@Suite struct RemoteMacDialerTests {
    private let laptop = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
    private let clock = ManualClock()

    @Test func resolvesAgainOnEveryDial() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        try await host.admit(laptop)
        // The host listens on 127.0.0.1 only, so nothing answers at ::1.
        let resolver = FakeResolver([.ipv6(.loopback)], [.ipv4(.loopback)])
        let transport = dialer(resolver).transport(to: named("studio.local", host.paired(at: port)))
        await #expect(throws: RemoteMacConnectionError.unreachable) { try await connect(transport) }
        try await connect(transport)
        #expect(await resolver.names == ["studio.local", "studio.local"])
        await transport.close()
        await host.tearDown()
    }

    @Test func triesTheNextAddress() async throws {
        let host = AdmissionHost(address: .ipv6(.loopback))
        let port = try await host.start()
        try await host.admit(laptop)
        // Nothing answers at 127.0.0.1, which is tried first.
        let resolver = FakeResolver([.ipv6(.loopback), .ipv4(.loopback)])
        let transport = dialer(resolver).transport(to: named("studio.local", host.paired(at: port)))
        try await connect(transport)
        await transport.close()
        await host.tearDown()
    }

    @Test func identifyingAHostSendsItNothing() async throws {
        let host = try await AnsweringHost { _, _ in .accepted }
        #expect(try await identify(host.address) == host.identity.id)
        host.stop()
        // A message would have been noted before the connection ended.
        #expect(await host.purposes.reduce(into: []) { $0.append($1) } == [])
    }

    /// Anyone can announce a Mac, and must not learn from that which laptop is near.
    @Test func whoeverIsOnlyIdentifiedSeesANewKeyEachTime() async throws {
        let (seen, see) = AsyncStream<RemoteMacID>.makeStream()
        let tls = RemoteMacTLS(identity: RemoteMacIdentity(privateKey: P256.Signing.PrivateKey()))
        let host = try await GreetingHost(using: tls.parameters {
            see.yield($0)
            return true
        })
        let address = RemoteMacAddress(host: "127.0.0.1", port: host.port.rawValue)
        // The host reads the laptop's key only after the laptop is done.
        let keys = FirstValue(stream: seen)
        _ = try await identify(address)
        let first = try await keys.next()
        _ = try await identify(address)
        let second = try await keys.next()
        host.stop()
        #expect(Set([first, second, laptop.id]).count == 3)
    }

    @Test func thisMacIsNotAnotherHost() async throws {
        let host = AdmissionHost(identity: laptop)
        let port = try await host.start()
        await #expect(throws: RemoteMacConnectionError.thisMac) { try await identify(host.address(at: port)) }
        await host.tearDown()
    }

    /// An announced name can lead to someone else's Mac on Tailscale.
    @Test func anAnnouncementLeadsOnlyToTheLocalNetwork() async throws {
        let resolver = FakeResolver(["100.64.0.1", "fd7a:115c:a1e0::1"])
        let candidate = RemoteMacCandidate(
            name: "Studio", address: RemoteMacAddress(host: "studio.local", port: 47611), source: .localNetwork
        )
        await #expect(throws: RemoteMacConnectionError.addressNotAllowed) {
            try await dialer(resolver).identify(candidate)
        }
        let rules = RemoteMacAddressRules(allowsLoopback: false)
        for address in ["192.168.1.2", "10.0.0.1", "fe80::1", "fd00::1"] as [NWEndpoint.Host] {
            #expect(rules.withoutTailscale().canDial(address))
        }
        for address in ["100.64.0.1", "::ffff:100.64.0.1", "fd7a:115c:a1e0::1"] as [NWEndpoint.Host] {
            #expect(rules.canDial(address))
            #expect(!rules.withoutTailscale().canDial(address))
        }
    }

    private func identify(_ address: RemoteMacAddress) async throws -> RemoteMacID {
        try await dialer(FakeResolver([.ipv4(.loopback)])).identify(
            RemoteMacCandidate(name: "Studio", address: address, source: .localNetwork)
        )
    }

    @Test func dialsAllowedAddressesWithIPv4First() {
        let dialer = dialer(FakeResolver(), allowsLoopback: false)
        #expect(dialer.dialable([
            "2600:1700::1", "fd00::1", "8.8.8.8", "192.168.1.2", "127.0.0.1", "fe80::1", "10.0.0.1"
        ]) == ["192.168.1.2", "10.0.0.1", "fd00::1", "fe80::1"])
    }

    @Test func publicAddressIsNotDialed() async throws {
        let resolver = FakeResolver(["2600:1700::1"])
        let address = RemoteMacAddress(host: "studio.example", port: 47611)
        await #expect(throws: RemoteMacConnectionError.addressNotAllowed) {
            try await pair(at: address, with: dialer(resolver))
        }
        // Without an address there is nothing to refuse.
        await #expect(throws: RemoteMacConnectionError.unreachable) {
            try await pair(at: address, with: dialer(FakeResolver()))
        }
    }

    /// The spec stops the retries for exactly the first four.
    @Test func onlyAFinalAnswerStopsRetries() {
        for error: RemoteMacConnectionError in [.notPaired, .differentKey, .unsupportedVersion, .blockedByPolicy] {
            #expect(!error.isRetryable)
        }
        // Anyone who can answer a name lookup can cause the first of these.
        for error: RemoteMacConnectionError in [.addressNotAllowed, .unavailable, .unreachable] {
            #expect(error.isRetryable)
        }
        // These come only from pairing, which a person starts.
        for error: RemoteMacConnectionError in [.codeNotAccepted, .thisMac] {
            #expect(!error.isRetryable)
        }
    }

    @Test func aSlowLookupDoesNotHoldUpTheDialer() async throws {
        let resolver = StuckResolver()
        let attempt = ObservedTask { [self] in
            try await pair(at: RemoteMacAddress(host: "studio.local", port: 47611), with: dialer(resolver))
        }
        try await Deadline().run { [clock] in try await clock.waitForSleepers() }
        clock.advance(by: .seconds(4))
        await #expect(throws: RemoteMacConnectionError.unreachable) { try await attempt.finish() }

        let canceled = ObservedTask { [self] in
            try await pair(at: RemoteMacAddress(host: "studio.local", port: 47611), with: dialer(resolver))
        }
        try await Deadline().run { [clock] in try await clock.waitForSleepers() }
        canceled.cancel()
        await #expect(throws: CancellationError.self) { try await canceled.finish() }
        await resolver.finish()
    }

    @Test func givesUpOnASilentAddressAfterFourSeconds() async throws {
        let silent = try await LoopbackListener(using: .tcp)
        let attempt = ObservedTask { [self] in try await pair(at: address(of: silent), with: dialer(SystemResolver())) }
        let accepted = LoopbackConnection(starting: try await FirstValue(stream: silent.connections).next())
        try await Deadline().run { [clock] in try await clock.waitForSleepers() }
        clock.advance(by: .seconds(4))
        await #expect(throws: RemoteMacConnectionError.unreachable) { try await attempt.finish() }
        accepted.close()
        silent.stop()
    }

    @Test func aHostThatNeverAnswersIsUnreachable() async throws {
        let tls = RemoteMacTLS(identity: RemoteMacIdentity(privateKey: P256.Signing.PrivateKey()))
        let silent = try await LoopbackListener(using: tls.parameters { _ in true })
        let attempt = ObservedTask { [self] in try await pair(at: address(of: silent), with: dialer(SystemResolver())) }
        let accepted = LoopbackConnection(starting: try await FirstValue(stream: silent.connections).next())
        // The message arrives, so the laptop now waits for the answer.
        try await accepted.waitUntilReady()
        _ = try await accepted.receive()
        try await Deadline().run { [clock] in try await clock.waitForSleepers() }
        clock.advance(by: .seconds(5))
        await #expect(throws: RemoteMacConnectionError.unreachable) { try await attempt.finish() }
        accepted.close()
        silent.stop()
    }

    /// The host has used up the code and saves this Mac next, so nobody can stop the pairing any more.
    @Test func cancelingAfterTheMessageStillGetsTheAnswer() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        let code = await host.offers.start()
        let (reached, reach) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        await host.afterRedeem.set {
            reach.yield()
            for await _ in released { break }
        }
        let attempts = AsyncStream<RemoteMacPairingAttempt>.makeStream()
        let dialer = dialer(SystemResolver())
        let caller = Task {
            let attempt = try await dialer.startPairing(at: host.address(at: port), code: code, name: "Air")
            attempts.continuation.yield(attempt)
            return await attempt.answer.value
        }
        try await FirstValue(stream: reached).next()
        let attempt = try await FirstValue(stream: attempts.stream).next()
        #expect(attempt.host == host.identity.id)
        caller.cancel()
        release.yield()
        guard case let .paired(paired) = try await Deadline().run({ await attempt.answer.value }) else {
            Issue.record("The host's answer was lost")
            return
        }
        #expect(paired.id == host.identity.id)
        #expect(try await host.store.pairings().laptops.map(\.id) == [laptop.id])

        // Now it can be taken back.
        try await Deadline().run { try await dialer.unpair(from: paired) }
        #expect(try await host.store.pairings().laptops.isEmpty)
        await host.tearDown()
    }

    @Test func anAttemptSaysWhetherTheHostMayHaveSavedThisMac() async throws {
        let refusing = try await AnsweringHost { _, _ in .codeNotAccepted }
        let closing = try await AnsweringHost { _, _ in nil }
        for (host, expected) in [(refusing, RemoteMacPairingAttempt.Answer.refused(.codeNotAccepted)), (closing, .unknown)] {
            let dialer = dialer(SystemResolver())
            let answer = try await Deadline().run {
                try await dialer.startPairing(at: host.address, code: PairingCode(), name: "Air").answer.value
            }
            #expect(answer == expected)
            host.stop()
        }
    }

    /// Only the host's own key can say so, and a host that is pairing has not proved one yet.
    @Test func answersThatDoNotFitAreUnreachable() async throws {
        let host = try await AnsweringHost { purpose, _ in
            switch purpose {
            case .connect: .codeNotAccepted
            case .pair: .notPaired
            case .unpair: nil
            }
        }
        await #expect(throws: RemoteMacConnectionError.unreachable) {
            try await connect(dialer(SystemResolver()).transport(to: host.paired))
        }
        await #expect(throws: RemoteMacConnectionError.unreachable) {
            try await pair(at: host.address, with: dialer(SystemResolver()))
        }
        await #expect(throws: RemoteMacConnectionError.unreachable) {
            try await Deadline().run { [self] in try await dialer(SystemResolver()).unpair(from: host.paired) }
        }
        host.stop()
    }

    @Test func closingEndsADialAndTheTransport() async throws {
        let silent = try await LoopbackListener(using: .tcp)
        let host = PairedHost(
            id: laptop.id, profile: AdmissionHost.profile, address: address(of: silent), pairedAt: .now
        )
        let transport = dialer(SystemResolver()).transport(to: host)
        await #expect(throws: CmxNetworkByteTransportError.notConnected) { try await transport.receive() }
        let attempt = ObservedTask { try await transport.connect() }
        let accepted = LoopbackConnection(starting: try await FirstValue(stream: silent.connections).next())
        await transport.close()
        await #expect(throws: CancellationError.self) { try await attempt.finish() }
        // The host's side ends too. First come the bytes with which TLS began.
        await #expect(throws: LoopbackConnection.Ended.self) { while true { _ = try await accepted.receive() } }

        await #expect(throws: CmxNetworkByteTransportError.alreadyClosed) { try await transport.connect() }
        #expect(try await transport.receive() == nil)
        silent.stop()
    }

    private func dialer(_ resolver: any RemoteMacResolving, allowsLoopback: Bool = true) -> RemoteMacDialer {
        RemoteMacDialer(
            identity: laptop, rules: RemoteMacAddressRules(allowsLoopback: allowsLoopback), resolver: resolver,
            clock: clock, isAllowed: { true }
        )
    }

    private func named(_ name: String, _ host: PairedHost) -> PairedHost {
        var host = host
        host.address = RemoteMacAddress(host: name, port: host.address.port)
        return host
    }

    private func address(of listener: LoopbackListener) -> RemoteMacAddress {
        RemoteMacAddress(host: "127.0.0.1", port: listener.port.rawValue)
    }

    private func connect(_ transport: any CmxByteTransport) async throws {
        try await Deadline().run { try await transport.connect() }
    }

    private func pair(at address: RemoteMacAddress, with dialer: RemoteMacDialer) async throws {
        _ = try await Deadline().run { try await dialer.pair(at: address, code: PairingCode(), name: "Air") }
    }
}
