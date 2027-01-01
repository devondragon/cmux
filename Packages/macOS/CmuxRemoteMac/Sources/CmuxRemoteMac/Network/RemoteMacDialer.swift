import CMUXMobileCore
import CmuxMobileTransport
import CryptoKit
import Foundation
import Network

/// The laptop's side: connects to a host, pairs with it, and unpairs from it.
///
/// Every dial looks up the address again and tries only addresses that a host would
/// accept. Except while pairing, a host that doesn't prove the stored key gets no
/// message at all.
///
/// ```swift
/// let dialer = RemoteMacDialer(identity: identity, rules: rules, isAllowed: { !policy.isBanned })
/// let attempt = try await dialer.startPairing(at: address, code: code, name: "MacBook Air")
/// guard case let .paired(host) = await attempt.answer.value else { return }
/// let transport = dialer.transport(to: host)
/// try await transport.connect()
/// ```
public struct RemoteMacDialer: Sendable {
    /// What came back for one message. The connection is still open.
    private struct Reply {
        let answer: RemoteMacAnswer
        let link: RemoteMacLink
    }

    /// For the lookup, and then for each address until TLS is done.
    private static let dialLimit: Duration = .seconds(4)
    /// The host closes the connection by then too.
    private static let answerLimit: Duration = .seconds(5)

    private let identity: RemoteMacIdentity
    private let rules: RemoteMacAddressRules
    private let resolver: any RemoteMacResolving
    private let clock: any Clock<Duration>
    private let isAllowed: @Sendable () -> Bool

    /// Makes a dialer.
    ///
    /// - Parameters:
    ///   - identity: This Mac's key.
    ///   - rules: Which addresses may be dialed.
    ///   - resolver: Looks up host names. The default asks the system.
    ///   - isAllowed: Whether policy allows connecting. It is asked before the lookup, before
    ///     each address and before the first message, and must not block.
    public init(
        identity: RemoteMacIdentity,
        rules: RemoteMacAddressRules,
        resolver: any RemoteMacResolving = SystemResolver(),
        isAllowed: @escaping @Sendable () -> Bool
    ) {
        self.init(
            identity: identity, rules: rules, resolver: resolver, clock: ContinuousClock(), isAllowed: isAllowed
        )
    }

    /// Makes a dialer whose time limits a test controls.
    init(
        identity: RemoteMacIdentity,
        rules: RemoteMacAddressRules,
        resolver: any RemoteMacResolving,
        clock: any Clock<Duration>,
        isAllowed: @escaping @Sendable () -> Bool
    ) {
        self.identity = identity
        self.rules = rules
        self.resolver = resolver
        self.clock = clock
        self.isAllowed = isAllowed
    }

    /// Makes a connection to a paired host. It doesn't dial yet.
    ///
    /// `connect()` on the result dials, checks the host's key and waits until the host
    /// accepts. It throws ``RemoteMacConnectionError``, or `CancellationError` when its task
    /// is canceled. After a failure it can be called again.
    ///
    /// - Parameter host: The host, with the address to dial.
    /// - Returns: The connection, for requests once `connect()` returned.
    public func transport(to host: PairedHost) -> any CmxByteTransport {
        RemoteMacTransport { try await connect(to: host) }
    }

    /// Asks whoever is at a candidate's address to prove its key, and leaves without sending a message.
    ///
    /// Nobody chose to contact that Mac yet. So it sees a key that is used only this once, and can't
    /// recognize this Mac by it.
    ///
    /// - Parameter candidate: Where a Mac might be. One from the local network is asked only there,
    ///   because anyone can announce an address that leads to someone else's Mac on Tailscale.
    /// - Returns: The identity of that Mac.
    /// - Throws: ``RemoteMacConnectionError``, which is ``RemoteMacConnectionError/thisMac`` when the
    ///   address leads back here. `CancellationError` when the task is canceled.
    public func identify(_ candidate: RemoteMacCandidate) async throws -> RemoteMacID {
        let stranger = RemoteMacDialer(
            identity: RemoteMacIdentity(privateKey: P256.Signing.PrivateKey()),
            rules: candidate.source == .localNetwork ? rules.withoutTailscale() : rules,
            resolver: resolver, clock: clock, isAllowed: isAllowed
        )
        let (link, host) = try await stranger.reach(candidate.address, expecting: nil)
        await link.connection.close()
        guard host != identity.id else { throw RemoteMacConnectionError.thisMac }
        return host
    }

    /// Asks the host that shows a code to pair.
    ///
    /// Canceling the task ends the dial. Once the host is about to get the message, it can save the
    /// pairing at any moment, so from then on the exchange goes on by itself until its time limit.
    /// See ``RemoteMacPairingAttempt/answer``.
    ///
    /// - Parameters:
    ///   - address: Where the host is.
    ///   - code: The code that the host shows.
    ///   - name: This Mac's name, for the host's list.
    /// - Returns: The attempt, as soon as the host has proved a key. This doesn't save the host.
    /// - Throws: ``RemoteMacConnectionError``, or `CancellationError` when the task is canceled. The
    ///   host then got no message.
    public func startPairing(
        at address: RemoteMacAddress, code: PairingCode, name: String
    ) async throws -> RemoteMacPairingAttempt {
        let (link, host) = try await reach(address, expecting: nil)
        let laptop = identity.id
        // The host cleans the name too. Doing it here keeps the message under its size limit.
        let purpose = RemoteMacHello.Purpose.pair(
            proof: code.proof(.laptop, host: host, laptop: laptop), name: RemoteMacProfile.cleanedName(name)
        )
        // A task of its own, which the caller's cancellation doesn't reach.
        let answer = Task { () -> RemoteMacPairingAttempt.Answer in
            guard let reply = try? await exchange(purpose, over: link) else { return .unknown }
            await reply.link.connection.close()
            switch reply.answer {
            case let .paired(proof, profile):
                // Without this, anyone who answers at the address would be saved as the host.
                guard code.accepts(proof, role: .host, host: host, laptop: laptop) else {
                    return .refused(.codeNotAccepted)
                }
                return .paired(PairedHost(id: host, profile: profile, address: address, pairedAt: Date()))
            case .codeNotAccepted:
                return .refused(.codeNotAccepted)
            case .notPaired:
                // This host's key isn't known yet, so it can't say that.
                return .refused(.unreachable)
            case let other:
                return .refused(refusal(other))
            }
        }
        return RemoteMacPairingAttempt(host: host, answer: answer)
    }

    /// Asks a host to remove this Mac.
    ///
    /// This doesn't change the laptop's own list. A host that doesn't have this Mac paired
    /// counts as success.
    ///
    /// - Parameter host: The host to leave.
    /// - Throws: ``RemoteMacConnectionError``. The host may then still list this Mac.
    ///   `CancellationError` when the task is canceled.
    public func unpair(from host: PairedHost) async throws {
        let reply = try await ask(host.address, expecting: host.id, .unpair)
        await reply.link.connection.close()
        guard reply.answer != .unpaired, reply.answer != .notPaired else { return }
        throw refusal(reply.answer)
    }

    private func connect(to host: PairedHost) async throws -> RemoteMacLink {
        let reply = try await ask(host.address, expecting: host.id, .connect)
        guard reply.answer == .accepted else {
            await reply.link.connection.close()
            throw refusal(reply.answer)
        }
        return reply.link
    }

    /// The error for an answer that has no meaning of its own for the caller.
    private func refusal(_ answer: RemoteMacAnswer) -> RemoteMacConnectionError {
        switch answer {
        case .notPaired: .notPaired
        case .unavailable: .unavailable
        case .unsupportedVersion: .unsupportedVersion
        case .accepted, .paired, .unpaired, .codeNotAccepted: .unreachable
        }
    }

    /// Dials, sends one message and waits for the answer.
    ///
    /// - Parameters:
    ///   - pinned: The only key to talk to.
    ///   - purpose: What to ask for.
    private func ask(
        _ address: RemoteMacAddress, expecting pinned: RemoteMacID, _ purpose: RemoteMacHello.Purpose
    ) async throws -> Reply {
        let (link, _) = try await reach(address, expecting: pinned)
        do {
            return try await exchange(purpose, over: link)
        } catch {
            try Task.checkCancellation()
            throw RemoteMacConnectionError.unreachable
        }
    }

    /// Dials, and checks that a message may be sent there.
    ///
    /// - Parameter pinned: The only key to talk to, or nil while pairing.
    private func reach(
        _ address: RemoteMacAddress, expecting pinned: RemoteMacID?
    ) async throws -> (RemoteMacLink, RemoteMacID) {
        do {
            let (link, host) = try await dial(address, expecting: pinned)
            do {
                guard host != identity.id else { throw RemoteMacConnectionError.thisMac }
                guard isAllowed() else { throw RemoteMacConnectionError.blockedByPolicy }
                try Task.checkCancellation()
                return (link, host)
            } catch {
                await link.connection.close()
                throw error
            }
        } catch {
            try Task.checkCancellation()
            throw error as? RemoteMacConnectionError ?? .unreachable
        }
    }

    /// Sends one message and waits for the answer. Closes the connection when that fails.
    private func exchange(_ purpose: RemoteMacHello.Purpose, over link: RemoteMacLink) async throws -> Reply {
        var link = link
        let limit = close(link.connection, after: Self.answerLimit)
        defer { limit.cancel() }
        do {
            try await link.send(RemoteMacHello(purpose: purpose))
            let answer = try await link.read(RemoteMacAnswer.self)
            return Reply(answer: answer, link: link)
        } catch {
            await link.connection.close()
            throw error
        }
    }

    /// Finds the first address where the host answers and finishes TLS.
    private func dial(
        _ address: RemoteMacAddress, expecting pinned: RemoteMacID?
    ) async throws -> (RemoteMacLink, RemoteMacID) {
        guard isAllowed() else { throw RemoteMacConnectionError.blockedByPolicy }
        guard let port = NWEndpoint.Port(rawValue: address.port) else { throw RemoteMacConnectionError.unreachable }
        let hosts = dialable(try await lookUp(address.host))
        guard !hosts.isEmpty else { throw RemoteMacConnectionError.addressNotAllowed }
        var failure = RemoteMacConnectionError.unreachable
        for host in hosts {
            guard isAllowed() else { throw RemoteMacConnectionError.blockedByPolicy }
            do {
                return try await dial(host, port, expecting: pinned)
            } catch {
                try Task.checkCancellation()
                // Another address may still lead to the right Mac. If none does, this says the most.
                if case RemoteMacConnectionError.differentKey = error { failure = .differentKey }
            }
        }
        throw failure
    }

    /// The addresses to try, in order: the allowed ones, IPv4 first.
    func dialable(_ hosts: [NWEndpoint.Host]) -> [NWEndpoint.Host] {
        let allowed = hosts.filter(rules.canDial)
        let isIPv4: (NWEndpoint.Host) -> Bool = { if case .ipv4 = $0 { true } else { false } }
        return allowed.filter(isIPv4) + allowed.filter { !isIPv4($0) }
    }

    /// Looks up a host without waiting longer than the limit.
    private func lookUp(_ name: String) async throws -> [NWEndpoint.Host] {
        let (results, result) = AsyncStream<[NWEndpoint.Host]>.makeStream()
        // On its own, because a lookup can't be canceled and a task group would wait for it.
        let lookup = Task { [resolver] in
            if let hosts = try? await resolver.addresses(for: name), !hosts.isEmpty { result.yield(hosts) }
            result.finish()
        }
        let limit = Task { [clock] in
            try await clock.sleep(for: Self.dialLimit)
            result.finish()
        }
        defer {
            lookup.cancel()
            limit.cancel()
        }
        for await hosts in results { return hosts }
        throw RemoteMacConnectionError.unreachable
    }

    /// Connects to one address and proves both keys.
    private func dial(
        _ host: NWEndpoint.Host, _ port: NWEndpoint.Port, expecting pinned: RemoteMacID?
    ) async throws -> (RemoteMacLink, RemoteMacID) {
        let tls = RemoteMacTLS(identity: identity)
        let (otherKeys, otherKey) = AsyncStream<Void>.makeStream()
        let parameters = try tls.parameters { id in
            guard let pinned, id != pinned else { return true }
            otherKey.yield()
            return false
        }
        let connection = NWConnection(host: host, port: port, using: parameters)
        // This initializer takes any connection that has not started yet.
        let transport = CmxNetworkByteTransport(acceptedConnection: connection)
        let limit = close(transport, after: Self.dialLimit)
        // Network.framework waits for a better network after a refused key, and there won't be one.
        let refusal = Task {
            for await _ in otherKeys {
                await transport.close()
                return true
            }
            return false
        }
        defer {
            limit.cancel()
            otherKey.finish()
        }
        do {
            try await transport.connect()
            guard let id = tls.peerID(of: connection) else { throw RemoteMacConnectionError.unreachable }
            guard pinned == nil || id == pinned else { throw RemoteMacConnectionError.differentKey }
            return (RemoteMacLink(transport), id)
        } catch {
            await transport.close()
            otherKey.finish()
            throw await refusal.value ? RemoteMacConnectionError.differentKey : error
        }
    }

    /// Closes a connection when time runs out, which ends whatever waits for it. Cancel the task in time.
    private func close(_ connection: CmxNetworkByteTransport, after limit: Duration) -> Task<Void, any Error> {
        Task { [clock] in
            try await clock.sleep(for: limit)
            await connection.close()
        }
    }
}
