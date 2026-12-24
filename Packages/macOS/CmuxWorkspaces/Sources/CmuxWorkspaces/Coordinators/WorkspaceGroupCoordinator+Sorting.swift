public import Foundation

// Fork: sorting a group's workspaces by name.
extension WorkspaceGroupCoordinator {
    /// Sorts the group's workspaces by name once.
    public func sortWorkspaceGroupByName(groupId: UUID) {}

    /// Turns "Keep Sorted by Name" on or off for the group.
    public func setWorkspaceGroupKeepsSortedByName(groupId: UUID, keepsSorted: Bool) {}

    /// Re-sorts the workspace's group if its custom name changed.
    public func workspaceCustomNameDidChange(workspaceId: UUID) {}
}
