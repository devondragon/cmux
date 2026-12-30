/// The record of which group on another Mac a workspace group follows.
///
/// It is saved with the group, in the session and in a saved copy. Workspace
/// IDs are the ones that the host uses, not the IDs of the views here.
public struct FollowedGroup: Codable, Hashable, Sendable {
    /// The most workspace IDs that a record takes, in all of its lists together.
    ///
    /// The host sends them, and the record is saved with every session. This is far more than anyone has, so only
    /// a host that means harm gets there.
    public static let maximumIDCount = 20_000
    /// The longest workspace ID that a record takes, in UTF-8 bytes. The host's own ones are UUIDs with 36.
    public static let maximumIDLength = 64

    /// The identity of the paired Mac, as `RemoteMacID.hex`.
    public let hostID: String
    /// The group's ID as the host sent it.
    public let groupID: String
    /// The last name that the host sent.
    public var name: String
    /// The last icon that the host sent, or `nil` for the default icon.
    public var icon: String?
    /// The last header workspace that the host sent.
    public var header: String?
    /// The host's workspaces of the group in the last order that it sent.
    public var order: [String]
    /// The host's workspaces that were in the group here when it was last
    /// brought in line with the host.
    ///
    /// One that is not in the group any more was closed or moved out by the
    /// user. Whoever takes it out for the host has to strike it from here.
    public var opened: Set<String>
    /// The workspaces that must not open here by themselves.
    ///
    /// The user closed them here or moved them out of the group here, or they
    /// were already open elsewhere on this Mac when the host had them in the group.
    public var dismissed: Set<String>

    /// Creates a record.
    ///
    /// - Parameters:
    ///   - hostID: The identity of the paired Mac, as `RemoteMacID.hex`.
    ///   - groupID: The group's ID as the host sent it.
    ///   - name: The host's name for the group.
    ///   - icon: The host's icon for the group, or `nil` for the default icon.
    ///   - header: The host's header workspace.
    ///   - order: The host's workspaces of the group in its order.
    ///   - opened: The workspaces that are open here.
    ///   - dismissed: The workspaces that must not open again by themselves.
    public init(
        hostID: String,
        groupID: String,
        name: String,
        icon: String? = nil,
        header: String? = nil,
        order: [String] = [],
        opened: Set<String> = [],
        dismissed: Set<String> = []
    ) {
        self.hostID = hostID
        self.groupID = groupID
        self.name = name
        self.icon = icon
        self.header = header
        self.order = order
        self.opened = opened
        self.dismissed = dismissed
    }

    /// Returns whether both records are about the same group of the same Mac,
    /// whatever else is in them.
    ///
    /// - Parameter other: The record to compare with.
    public func followsSameGroup(as other: FollowedGroup) -> Bool {
        hostID == other.hostID && groupID == other.groupID
    }

    /// Whether the record is small enough to be stored: no more IDs than
    /// ``maximumIDCount``, and none longer than ``maximumIDLength``.
    ///
    /// A record that doesn't fit must not be shortened, because a workspace that
    /// is missing from it could open again or never close. Keep the earlier one.
    public var fitsLimits: Bool {
        let ids = [order, Array(opened), Array(dismissed), [header].compactMap { $0 }]
        return order.count + opened.count + dismissed.count <= Self.maximumIDCount
            && ids.joined().allSatisfy { $0.utf8.count <= Self.maximumIDLength }
    }

    private enum CodingKeys: String, CodingKey {
        case hostID, groupID, name, icon, header, order, opened, dismissed
    }

    /// Encodes the record. Equal records give equal data, because a saved copy
    /// is written again when its data changed, and sets have no fixed order.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(hostID, forKey: .hostID)
        try container.encode(groupID, forKey: .groupID)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encodeIfPresent(header, forKey: .header)
        try container.encode(order, forKey: .order)
        try container.encode(opened.sorted(), forKey: .opened)
        try container.encode(dismissed.sorted(), forKey: .dismissed)
    }
}
