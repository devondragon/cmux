import CMUXMobileCore
import CmuxMobileTransport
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
/// let host = try await dialer.pair(at: address, code: code, name: "MacBook Air")
/// let transport = dialer.transport(to: host)
/// try await transport.connect()
/// ```
public struct RemoteMacDialer: Sendable {
    /// What came back for one message. The connection is still open.
    private struct Reply {
        let host: RemoteMacID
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

    /// Pairs with the host that shows a code.
    ///
    /// The host saves the pairing first. If this throws ``RemoteMacConnectionError/unreachable``,
    /// the host may list this Mac already. Pairing again with a new code replaces that entry.
    ///
    /// - Parameters:
    ///   - address: Where the host is.
    ///   - code: The code that the host shows.
    ///   - name: This Mac's name, for the host's list.
    /// - Returns: The host to save. This doesn't save it.
    /// - Throws: ``RemoteMacConnectionError``, or `CancellationError` when the task is canceled.
    public func pair(at address: RemoteMacAddress, code: PairingCode, name: String) async throws -> PairedHost {
        let laptop = identity.id
        let reply = try await ask(address, expecting: nil) { host in
            // The host cleans the name too. Doing it here keeps the message under its size limit.
            .pair(proof: code.proof(.laptop, host: host, laptop: laptop), name: RemoteMacProfile.cleanedName(name))
        }
        await reply.link.connection.close()
        switch reply.answer {
        case let .paired(proof, profile):
            // Without this, anyone who answers at the address would be saved as the host.
            guard code.accepts(proof, role: .host, host: reply.host, laptop: laptop) else {
                throw RemoteMacConnectionError.codeNotAccepted
            }
            return PairedHost(id: reply.host, profile: profile, address: address, pairedAt: Date())
        case .codeNotAccepted:
            throw RemoteMacConnectionError.codeNotAccepted
        case .notPaired:
            // This host's key isn't known yet, so it can't say that.
            throw RemoteMacConnectionError.unreachable
        case let other:
            throw refusal(other)
        }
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
        let reply = try await ask(host.address, expecting: host.id) { _ in .unpair }
        await reply.link.connection.close()
        guard reply.answer != .unpaired, reply.answer != .notPaired else { return }
        throw refusal(reply.answer)
    }

    private func connect(to host: PairedHost) async throws -> RemoteMacLink {
        let reply = try await ask(host.address, expecting: host.id) { _ in .connect }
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
    ///   - pinned: The only key to talk to, or nil while pairing.
    ///   - purpose: Makes the message for the host that answered.
    private func ask(
        _ address: RemoteMacAddress,
        expecting pinned: RemoteMacID?,
        _ purpose: (RemoteMacID) -> RemoteMacHello.Purpose
    ) async throws -> Reply {
        do {
            var (link, host) = try await dial(address, expecting: pinned)
            let limit = close(link.connection, after: Self.answerLimit)
            defer { limit.cancel() }
            do {
                guard host != identity.id else { throw RemoteMacConnectionError.thisMac }
                guard isAllowed() else { throw RemoteMacConnectionError.blockedByPolicy }
                try await link.send(RemoteMacHello(purpose: purpose(host)))
                let answer = try await link.read(RemoteMacAnswer.self)
                return Reply(host: host, answer: answer, link: link)
            } catch {
                await link.connection.close()
                throw error
            }
        } catch {
            try Task.checkCancellation()
            throw error as? RemoteMacConnectionError ?? .unreachable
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
