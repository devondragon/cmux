/// The record of which group on another Mac a workspace group follows.
public struct FollowedGroup: Codable, Hashable, Sendable {
    public let hostID: String
    public let groupID: String
    public var name: String
    public var icon: String?
    public var header: String?
    public var order: [String]
    public var opened: Set<String>
    public var dismissed: Set<String>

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
}
