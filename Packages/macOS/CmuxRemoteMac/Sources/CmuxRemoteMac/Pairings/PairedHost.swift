import Foundation

/// A Mac that this one may connect to.
public struct PairedHost: Codable, Identifiable, Equatable, Sendable {
    /// The identity of the host's key, which the host must prove on every connection.
    public let id: RemoteMacID
    /// What the host said about itself when it paired.
    public let profile: RemoteMacProfile
    /// Where to reach the host. It can change without pairing again.
    public var address: RemoteMacAddress
    /// When this Mac last paired with the host.
    public let pairedAt: Date

    /// Makes an entry.
    ///
    /// - Parameters:
    ///   - id: The identity of the host's key.
    ///   - profile: What the host said about itself.
    ///   - address: Where to reach the host.
    ///   - pairedAt: When this Mac paired with it.
    public init(id: RemoteMacID, profile: RemoteMacProfile, address: RemoteMacAddress, pairedAt: Date) {
        self.id = id
        self.profile = profile
        self.address = address
        self.pairedAt = pairedAt
    }
}
