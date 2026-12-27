import CMUXMobileCore
import CmuxMobileTransport
import Foundation

/// A connection between two paired Macs, after or including its first messages.
///
/// On the host it starts out connected. On the laptop ``connect()`` dials, checks
/// the host's key and waits until the host accepts. A dial that failed can be tried
/// again, and looks up the address again.
///
/// One caller at a time may use ``connect()``, because canceling it ends the dial for
/// everyone who waits for it. `MobileCoreRPCSession` keeps to this: it makes a transport for
/// each connection and calls `connect()` on it once, in one task that all its requests share.
actor RemoteMacTransport: CmxByteTransport {
    private let dial: @Sendable () async throws -> RemoteMacLink
    private var link: RemoteMacLink?
    private var attempt: Task<Void, any Error>?
    private var isClosed = false

    /// Makes the laptop's side, which isn't connected yet.
    init(dial: @escaping @Sendable () async throws -> RemoteMacLink) {
        self.dial = dial
    }

    /// Makes the host's side, for a laptop that was let in.
    init(_ link: RemoteMacLink) {
        self.link = link
        dial = { throw CmxNetworkByteTransportError.alreadyClosed }
    }

    /// Connects, unless it is connected already.
    ///
    /// - Throws: ``RemoteMacConnectionError``, `CancellationError` when the task is canceled or
    ///   ``close()`` ends the dial, or `CmxNetworkByteTransportError.alreadyClosed` after ``close()``.
    func connect() async throws {
        guard !isClosed else { throw CmxNetworkByteTransportError.alreadyClosed }
        if let link { return try await link.connection.connect() }
        let attempt = attempt ?? Task { try await open() }
        self.attempt = attempt
        try await withTaskCancellationHandler {
            try await attempt.value
        } onCancel: {
            attempt.cancel()
        }
    }

    private func open() async throws {
        defer { attempt = nil }
        let link = try await dial()
        guard !isClosed else {
            await link.connection.close()
            throw CmxNetworkByteTransportError.alreadyClosed
        }
        self.link = link
    }

    /// Returns what arrived together with the last of the first messages, and then what follows.
    func receive() async throws -> Data? {
        if isClosed { return nil }
        guard let connection = link?.connection else { throw CmxNetworkByteTransportError.notConnected }
        if let bytes = link?.takeUnread() { return bytes }
        return try await connection.receive()
    }

    func send(_ data: Data) async throws {
        guard !isClosed else { throw CmxNetworkByteTransportError.alreadyClosed }
        guard let link else { throw CmxNetworkByteTransportError.notConnected }
        try await link.connection.send(data)
    }

    /// Ends the connection, or the dial that would make it. It can't be opened again.
    func close() async {
        isClosed = true
        attempt?.cancel()
        await link?.connection.close()
    }
}
