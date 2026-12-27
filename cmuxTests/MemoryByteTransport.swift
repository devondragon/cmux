import CMUXMobileCore
import Foundation

/// One end of a connection that exists only in memory.
struct MemoryByteTransport: CmxByteTransport {
    struct Closed: Error {}

    private let incoming: AsyncStream<Data>
    private let incomingEnd: AsyncStream<Data>.Continuation
    private let outgoing: AsyncStream<Data>.Continuation

    /// Makes both ends. Closing one ends the other.
    static func pair() -> (host: MemoryByteTransport, laptop: MemoryByteTransport) {
        let (toHost, hostEnd) = AsyncStream<Data>.makeStream()
        let (toLaptop, laptopEnd) = AsyncStream<Data>.makeStream()
        return (
            MemoryByteTransport(incoming: toHost, incomingEnd: hostEnd, outgoing: laptopEnd),
            MemoryByteTransport(incoming: toLaptop, incomingEnd: laptopEnd, outgoing: hostEnd)
        )
    }

    func connect() async throws {}

    func receive() async throws -> Data? {
        for await data in incoming { return data }
        return nil
    }

    func send(_ data: Data) async throws {
        if case .terminated = outgoing.yield(data) { throw Closed() }
    }

    func close() async {
        outgoing.finish()
        incomingEnd.finish()
    }
}
