import Foundation
import Network

/// One end of a connection over 127.0.0.1, started as soon as it is made.
struct LoopbackConnection: Sendable {
    /// Thrown when the connection ended before the awaited event.
    struct Ended: Error {
        /// What Network.framework reported, or nil when the peer closed cleanly.
        let reason: NWError?
    }

    let connection: NWConnection
    private let states: AsyncStream<NWConnection.State>

    /// Starts `connection`, which a listener handed over or the caller made.
    init(starting connection: NWConnection) {
        let (states, continuation) = AsyncStream<NWConnection.State>.makeStream()
        self.connection = connection
        self.states = states
        connection.stateUpdateHandler = { continuation.yield($0) }
        connection.start(queue: DispatchQueue(label: "loopback-connection"))
    }

    /// Dials a listener on this Mac.
    init(to port: NWEndpoint.Port, using parameters: NWParameters) {
        self.init(starting: NWConnection(host: .ipv4(.loopback), port: port, using: parameters))
    }

    /// Waits for `.ready`. Call it once per connection.
    ///
    /// - Throws: ``Ended`` when the connection fails or waits for a new network path.
    func waitUntilReady() async throws {
        try await Deadline().run { [states] in
            for await state in states {
                switch state {
                case .ready: return
                case let .failed(error), let .waiting(error): throw Ended(reason: error)
                case .cancelled: throw Ended(reason: nil)
                default: continue
                }
            }
            throw CancellationError()
        }
    }

    /// Sends `data` and waits until it is handed to the network.
    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: Ended(reason: error))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// Waits for the next bytes from the peer.
    ///
    /// - Throws: ``Ended`` when the connection ends without any.
    func receive() async throws -> Data {
        try await Deadline().run { [connection] in
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, error in
                        if let data, !data.isEmpty {
                            continuation.resume(returning: data)
                        } else {
                            continuation.resume(throwing: Ended(reason: error))
                        }
                    }
                }
            } onCancel: {
                connection.cancel()
            }
        }
    }

    func close() {
        connection.cancel()
    }
}
