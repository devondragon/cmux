import CryptoKit
import Foundation

/// The one-time code that shows two Macs that the same person is at both.
///
/// The host shows the code and the user types it on the laptop. The code itself is
/// never sent. Each Mac sends a ``proof(_:host:laptop:)`` instead, which also covers
/// both Macs' keys, so a relay between them can't pass one on.
///
/// ```swift
/// let code = PairingCode()
/// let proof = code.proof(.laptop, host: hostID, laptop: laptopID)
/// code.accepts(proof, role: .laptop, host: hostID, laptop: laptopID) // true
/// ```
///
/// Printing, dumping or logging a code shows no characters. Only ``display`` does.
public struct PairingCode: Equatable, Sendable {
    /// The Mac that makes a proof.
    public enum Role: String, Sendable {
        /// The Mac that connects.
        case laptop
        /// The Mac whose workspaces are used.
        case host
    }

    private static let length = 16
    /// 32 characters, so each one is 5 random bits. `I`, `L`, `O` and `U` are left out.
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)

    /// The code in uppercase ASCII, without hyphens.
    private let characters: [UInt8]

    /// Makes a new code of 80 random bits from the system generator.
    public init() {
        var generator = SystemRandomNumberGenerator()
        characters = (0..<Self.length).map { _ in
            Self.alphabet[Int.random(in: Self.alphabet.indices, using: &generator)]
        }
    }

    /// Reads a code that someone typed or pasted.
    ///
    /// Case, spaces and hyphens don't matter. `O` reads as `0`, and `I` and `L` as `1`.
    ///
    /// - Parameter typed: The text to read. Anything but 16 characters of a code gives nil.
    public init?(typed: String) {
        var characters: [UInt8] = []
        for character in typed where !character.isWhitespace && character != "-" {
            guard let ascii = character.asciiValue else { return nil }
            let isLowercase = (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(ascii)
            let read: UInt8 = switch isLowercase ? ascii - 32 : ascii {
            case UInt8(ascii: "O"): UInt8(ascii: "0")
            case UInt8(ascii: "I"), UInt8(ascii: "L"): UInt8(ascii: "1")
            case let other: other
            }
            guard Self.alphabet.contains(read) else { return nil }
            characters.append(read)
        }
        guard characters.count == Self.length else { return nil }
        self.characters = characters
    }

    /// The code as people read it, such as `K7QX-92MD-4HTP-W3RC`.
    ///
    /// This is the only way to read the code. Show it to the user and never log it.
    public var display: String {
        stride(from: 0, to: Self.length, by: 4)
            .map { String(decoding: characters[$0..<$0 + 4], as: UTF8.self) }
            .joined(separator: "-")
    }

    /// Makes the message that shows the other Mac that this one has the code.
    ///
    /// - Parameter role: The Mac that sends the proof.
    /// - Parameter host: The host's identity, from its TLS key.
    /// - Parameter laptop: The laptop's identity, from its TLS key.
    /// - Returns: A 32-byte HMAC-SHA256.
    public func proof(_ role: Role, host: RemoteMacID, laptop: RemoteMacID) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message(role, host: host, laptop: laptop), using: key))
    }

    /// Checks a proof from the other Mac in constant time.
    ///
    /// - Parameter proof: The bytes that the other Mac sent.
    /// - Parameter role: The Mac that sent them.
    /// - Parameter host: The host's identity, from its TLS key.
    /// - Parameter laptop: The laptop's identity, from its TLS key.
    /// - Returns: Whether the sender has this code and saw the same two keys.
    public func accepts(_ proof: Data, role: Role, host: RemoteMacID, laptop: RemoteMacID) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(
            proof,
            authenticating: message(role, host: host, laptop: laptop),
            using: key
        )
    }

    private var key: SymmetricKey { SymmetricKey(data: characters) }

    /// The bytes that a proof covers. Both identities are 32 bytes, so they need no separator.
    private func message(_ role: Role, host: RemoteMacID, laptop: RemoteMacID) -> Data {
        Data("dmux-pair-v1".utf8) + [0] + Data(role.rawValue.utf8) + [0] + host.bytes + laptop.bytes
    }
}

extension PairingCode: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Fixed text without the code.
    public var description: String { "PairingCode(hidden)" }

    /// Fixed text without the code.
    public var debugDescription: String { description }

    /// A mirror without children, so that `dump` can't show the code.
    public var customMirror: Mirror { Mirror(self, children: []) }
}
