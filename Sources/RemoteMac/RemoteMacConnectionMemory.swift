import CmuxWorkspaces

/// Fork: what the group follower knows from the current connection to one host. Each connection starts empty.
struct RemoteMacConnectionMemory {
    /// The host's groups that a list had, itself or a workspace that the group's record knows. Until then the
    /// host may have come back without its session, and nothing of the group closes.
    var seenGroups: Set<String> = []
    /// The list that each of the host's groups was brought in line with last. There is nothing to do for the
    /// group until the host sends another one.
    var settledLists: [String: HostGroupList] = [:]
    /// How far the list went when something of a group should have left or closed, and the host didn't confirm
    /// it with a whole list. It isn't asked again before it sends something new.
    var unconfirmedPositions: [String: DeviceLink.ListPosition] = [:]
}
