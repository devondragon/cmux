public import Foundation

// Fork: groups that follow a group on another Mac.
extension WorkspaceGroupCoordinator {
    /// Stores which group on another Mac the group follows, or `nil` to stop following.
    ///
    /// This changes nothing else about the group.
    public func setFollowedGroup(groupId: UUID, _ follows: FollowedGroup?) {
        guard let index = model.workspaceGroups.firstIndex(where: { $0.id == groupId }),
              model.workspaceGroups[index].follows != follows else { return }
        model.workspaceGroups[index].follows = follows
    }

    /// Puts these members into this order, in the places that they have now.
    ///
    /// Other members keep their places, the header stays first, and pinned
    /// workspaces stay ahead of the others. Does nothing while "Keep Sorted by
    /// Name" is on. Nothing is published if the members are already in order.
    ///
    /// - Parameters:
    ///   - groupId: The group to arrange.
    ///   - order: The members to arrange. IDs that are not members are ignored.
    public func arrangeMembers(groupId: UUID, order: [UUID]) {
        guard let group = model.workspaceGroups.first(where: { $0.id == groupId }),
              !group.keepsSortedByName else { return }
        var places = Dictionary(
            order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first }
        )
        places[group.anchorWorkspaceId] = nil
        publishMoves(model.arrangeMembers(of: group) { members in
            let arranged = members
                .filter { places[$0.id] != nil }
                .sorted { places[$0.id, default: 0] < places[$1.id, default: 0] }
            var pinned = arranged.filter(\.isPinned).makeIterator()
            var others = arranged.filter { !$0.isPinned }.makeIterator()
            return members.map { member in
                guard places[member.id] != nil else { return member }
                return (member.isPinned ? pinned.next() : others.next()) ?? member
            }
        })
    }

    /// Makes the next member the header if this workspace is the header, so that
    /// it can leave without ending the group.
    ///
    /// - Parameter workspaceId: The workspace that is about to leave its group.
    /// - Returns: Whether its group has another member and so can go on without it.
    public func handOverHeader(from workspaceId: UUID) -> Bool {
        guard let groupId = model.tabsById[workspaceId]?.groupId,
              let group = model.workspaceGroups.first(where: { $0.id == groupId }),
              let next = model.tabs.first(where: { $0.groupId == groupId && $0.id != workspaceId })
        else { return false }
        if group.liveAnchorWorkspaceId == workspaceId {
            setWorkspaceGroupAnchor(groupId: groupId, workspaceId: next.id)
        }
        return true
    }
}
