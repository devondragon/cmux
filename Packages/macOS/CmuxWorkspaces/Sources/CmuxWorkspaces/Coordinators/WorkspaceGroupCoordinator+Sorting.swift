public import Foundation

// Fork: sorting a group's workspaces by name.
extension WorkspaceGroupCoordinator {
    /// Sorts the group's workspaces by the names shown in the sidebar, once.
    ///
    /// The header stays first and pinned workspaces stay ahead of the others.
    /// "Keep Sorted by Name" stays as it is. Nothing is published if the
    /// workspaces are already in order.
    public func sortWorkspaceGroupByName(groupId: UUID) {
        publishMoves(model.sortGroup(groupId: groupId))
    }

    /// Turns "Keep Sorted by Name" on or off for the group. Turning it on sorts
    /// the group right away. Turning it off leaves the order alone.
    public func setWorkspaceGroupKeepsSortedByName(groupId: UUID, keepsSorted: Bool) {
        guard let index = model.workspaceGroups.firstIndex(where: { $0.id == groupId }),
              model.workspaceGroups[index].keepsSortedByName != keepsSorted else { return }
        model.workspaceGroups[index].keepsSortedByName = keepsSorted
        if keepsSorted { sortWorkspaceGroupByName(groupId: groupId) }
    }

    /// Sorts the workspace's group again if it has "Keep Sorted by Name" on.
    ///
    /// Call this after a custom name was set or cleared, not when a running
    /// program changed the title. The reorder event names this workspace first,
    /// because listeners take the first one as the event's subject.
    public func workspaceCustomNameDidChange(workspaceId: UUID) {
        guard let groupId = model.tabsById[workspaceId]?.groupId else { return }
        let movedIds = model.settleGroupOrder(groupId: groupId)
        publishMoves(
            movedIds.filter { $0 == workspaceId } + movedIds.filter { $0 != workspaceId }
        )
    }

    /// Publishes a new order. Nothing is published if no workspace moved.
    func publishMoves(_ movedWorkspaceIds: [UUID]) {
        guard !movedWorkspaceIds.isEmpty else { return }
        host?.workspaceOrderDidChange(movedWorkspaceIds: movedWorkspaceIds)
    }
}
