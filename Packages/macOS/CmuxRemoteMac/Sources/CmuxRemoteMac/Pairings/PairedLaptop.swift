import Foundation

/// A Mac that may connect to this one and use its workspaces.
public struct PairedLaptop: Codable, Identifiable, Equatable, Sendable {
    /// The identity of the laptop's key. Access depends on this and nothing else.
    public let id: RemoteMacID
    /// The laptop's name, cleaned by the same rule as ``RemoteMacProfile/name``.
    public let name: String
    /// When the laptop last paired.
    public let pairedAt: Date

    /// Makes an entry and cleans its name.
    ///
    /// - Parameters:
    ///   - id: The identity of the laptop's key.
    ///   - name: The name the laptop sent.
    ///   - pairedAt: When it paired.
    public init(id: RemoteMacID, name: String, pairedAt: Date) {
        self.id = id
        self.name = RemoteMacProfile.cleanedName(name)
        self.pairedAt = pairedAt
    }

    /// Reads an entry and cleans its name.
    ///
    /// - Parameter decoder: The decoder to read from.
    /// - Throws: `DecodingError` when a field is missing or damaged.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(RemoteMacID.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            pairedAt: try container.decode(Date.self, forKey: .pairedAt)
        )
    }
}
