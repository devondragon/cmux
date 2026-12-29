import Foundation

/// Reads and writes the messages that start a connection.
///
/// A message is its length as four bytes, highest first, and then that much JSON.
struct RemoteMacFrameCoder: Sendable {
    enum Failure: Error, Equatable {
        /// The message is longer than ``RemoteMacFrameCoder/maximumLength``.
        case tooLong
    }

    /// The most JSON that one message may hold, in bytes.
    static let maximumLength = 4096
    private static let headerLength = 4

    /// Makes the bytes to send.
    func frame(_ message: some Encodable) throws -> Data {
        let json = try JSONEncoder().encode(message)
        guard json.count <= Self.maximumLength else { throw Failure.tooLong }
        return withUnsafeBytes(of: UInt32(json.count).bigEndian) { Data($0) } + json
    }

    /// Takes one message from the front of a buffer and leaves the bytes after it.
    ///
    /// - Returns: Nil, with the buffer unchanged, until the whole message is there.
    /// - Throws: ``Failure/tooLong`` as soon as the length is known, or an error from decoding.
    func message<Message: Decodable>(_ type: Message.Type, from buffer: inout Data) throws -> Message? {
        guard buffer.count >= Self.headerLength else { return nil }
        let length = buffer.prefix(Self.headerLength).reduce(0) { $0 << 8 | Int($1) }
        guard length <= Self.maximumLength else { throw Failure.tooLong }
        guard buffer.count >= Self.headerLength + length else { return nil }
        let rest = buffer.dropFirst(Self.headerLength)
        let message = try JSONDecoder().decode(type, from: Data(rest.prefix(length)))
        buffer = Data(rest.dropFirst(length))
        return message
    }
}
