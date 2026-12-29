import CmuxMobileTransport
import Foundation

/// An encrypted connection, with the bytes that arrived after the last message read from it.
struct RemoteMacLink: Sendable {
    /// Thrown when the connection ends before a whole message arrives.
    struct Ended: Error {}

    let connection: CmxNetworkByteTransport
    private(set) var unread = Data()

    init(_ connection: CmxNetworkByteTransport) {
        self.connection = connection
    }

    /// Sends a message and waits until it is handed to the network.
    func send(_ message: some Encodable & Sendable) async throws {
        try await connection.send(try RemoteMacFrameCoder().frame(message))
    }

    /// Waits for a message. The caller limits how long, by closing the connection.
    mutating func read<Message: Decodable>(_ type: Message.Type) async throws -> Message {
        while true {
            if let message = try RemoteMacFrameCoder().message(type, from: &unread) { return message }
            guard let bytes = try await connection.receive() else { throw Ended() }
            unread += bytes
        }
    }

    /// Removes and returns the unread bytes, or nil when there are none.
    mutating func takeUnread() -> Data? {
        guard !unread.isEmpty else { return nil }
        defer { unread = Data() }
        return unread
    }
}
