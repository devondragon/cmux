import Foundation
import Network

/// A loopback host that sends one byte on every connection that becomes ready.
struct GreetingHost: Sendable {
    /// What happened to one incoming connection.
    enum Outcome: Sendable {
        case greeted(LoopbackConnection)
        case refused(any Error)
    }

    static let greeting = Data([0x2A])

    let port: NWEndpoint.Port
    private let listener: LoopbackListener
    private let outcomes: AsyncStream<Outcome>

    init(using parameters: NWParameters) async throws {
        let listener = try await LoopbackListener(using: parameters)
        let (outcomes, continuation) = AsyncStream<Outcome>.makeStream()
        self.listener = listener
        self.outcomes = outcomes
        port = listener.port
        Task {
            await withDiscardingTaskGroup { group in
                for await connection in listener.connections {
                    group.addTask {
                        let peer = LoopbackConnection(starting: connection)
                        do {
                            try await peer.waitUntilReady()
                            try await peer.send(Self.greeting)
                            continuation.yield(.greeted(peer))
                        } catch {
                            peer.close()
                            continuation.yield(.refused(error))
                        }
                    }
                }
            }
            continuation.finish()
        }
    }

    /// The outcome of the next connection, in the order they were decided.
    func nextOutcome() async throws -> Outcome {
        try await Deadline().run { [outcomes] in
            for await outcome in outcomes { return outcome }
            throw CancellationError()
        }
    }

    func stop() {
        listener.stop()
    }
}
