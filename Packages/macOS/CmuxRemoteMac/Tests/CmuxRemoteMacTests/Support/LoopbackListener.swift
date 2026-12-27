import Foundation
import Network

/// A listener on 127.0.0.1 with a port that macOS picks.
struct LoopbackListener: Sendable {
    let port: NWEndpoint.Port
    /// Incoming connections, not started yet. Ends after ``stop()``.
    let connections: AsyncStream<NWConnection>
    private let listener: NWListener

    /// Returns once the port accepts connections.
    init(using parameters: NWParameters) async throws {
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let (connections, accepted) = AsyncStream<NWConnection>.makeStream()
        let (states, changes) = AsyncStream<NWListener.State>.makeStream()
        listener.newConnectionHandler = { accepted.yield($0) }
        listener.stateUpdateHandler = { state in
            changes.yield(state)
            if case .cancelled = state { accepted.finish() }
        }
        listener.start(queue: DispatchQueue(label: "loopback-listener"))
        port = try await Deadline().run {
            for await state in states {
                switch state {
                case .ready:
                    if let port = listener.port { return port }
                case let .failed(error), let .waiting(error):
                    throw error
                default:
                    continue
                }
            }
            throw CancellationError()
        }
        self.listener = listener
        self.connections = connections
    }

    func stop() {
        listener.cancel()
    }
}
