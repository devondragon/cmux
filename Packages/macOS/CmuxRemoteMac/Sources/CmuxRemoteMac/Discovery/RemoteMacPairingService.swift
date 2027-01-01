import Foundation
import Network

/// What a host announces with Bonjour while it shows a pairing code.
///
/// Everyone on the local network can read it, and anyone there can announce something else.
public struct RemoteMacPairingService: Equatable, Sendable {
    /// The Bonjour service type. The app's `NSBonjourServices` has to list it.
    public static let type = "_dmux-pair._tcp"
    /// Keeps the announcement on the local network.
    static let domain = "local."
    private static let addressKey = "address"
    private static let maximumNameBytes = 63

    /// The Mac's name, which is at most 63 bytes long. Bonjour adds a number if another Mac has the same one.
    public let name: String
    /// Where the Mac listens. The host is its `.local` name.
    public let address: RemoteMacAddress

    /// Describes this Mac.
    ///
    /// - Parameters:
    ///   - name: The Mac's name. It is cut to the length that Bonjour allows.
    ///   - address: Where it listens.
    /// - Returns: Nil when the address isn't a `.local` name.
    public init?(name: String, address: RemoteMacAddress) {
        guard address.host.lowercased().hasSuffix(".local") else { return nil }
        var name = RemoteMacProfile.cleanedName(name)
        while name.utf8.count > Self.maximumNameBytes { name.removeLast() }
        self.name = name
        self.address = address
    }

    /// Reads another Mac's announcement.
    ///
    /// Only a `.local` name counts, so an announcement can't make this Mac look up other names.
    init?(name: String, record: NWTXTRecord) {
        // In lowercase, so one Mac has one address.
        guard let typed = record[Self.addressKey]?.lowercased(), let address = RemoteMacAddress(typed: typed) else {
            return nil
        }
        self.init(name: name, address: address)
    }

    /// The announcement's text record.
    var record: NWTXTRecord { NWTXTRecord([Self.addressKey: address.display]) }
}
