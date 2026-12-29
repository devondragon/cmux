import Foundation

/// The first message on every connection. The laptop sends it and the host answers with a ``RemoteMacAnswer``.
struct RemoteMacHello: Codable, Equatable {
    /// The version that this app speaks.
    static let currentVersion = 1

    /// What the laptop wants.
    enum Purpose: Codable, Equatable {
        /// Use the host's workspaces.
        case connect
        /// Pair, with the laptop's ``PairingCode/proof(_:host:laptop:)`` and its name.
        case pair(proof: Data, name: String)
        /// Remove the pairing of the key that sends this.
        case unpair
    }

    /// Thrown while reading a message of another version.
    struct UnsupportedVersion: Error, Equatable {
        let version: Int
    }

    let version: Int
    let purpose: Purpose

    init(version: Int = currentVersion, purpose: Purpose) {
        self.version = version
        self.purpose = purpose
    }

    /// Checks the version first, because another version may word its purpose in a way that can't be read here.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else { throw UnsupportedVersion(version: version) }
        purpose = try container.decode(Purpose.self, forKey: .purpose)
    }
}
