/// What has to change in a followed group so that it matches the host again.
public struct FollowedGroupPlan: Equatable, Sendable {
    public var record: FollowedGroup
    public var name: String?
    public var icon: String??
    public var header: String?
    public var opens: [String] = []
    public var joins: [String] = []
    public var leaves: [String] = []
    public var closes: [String] = []
    public var order: [String] = []
    public var removesAnything: Bool { false }

    public init(record: FollowedGroup, list: HostGroupList, view: FollowedGroupView, hasSeenGroup: Bool) {
        self.record = record
    }
}
