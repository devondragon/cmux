import Foundation

// Fork: "Keep Sorted by Name" for workspace groups.
//
// `settledMembers(_:of:)` is the only place that applies the option. Every
// change of membership, pins or header reaches it through
// `normalizeWorkspaceGroupRunsPreservingOrder`, and a custom name reaches it
// through `settleGroupOrder(groupId:)`. Its result goes into `tabs` directly, so
// a sort never starts another one.
extension WorkspacesModel {
    // MARK: Restored windows

    /// Keeps the order that a restored window came back with. Without this, the
    /// next change anywhere in the window would sort the groups by the live
    /// titles of that moment.
    public func acceptRestoredWorkspaceGroupOrder() {
        let membersByGroupId = Dictionary(grouping: tabs.filter { $0.groupId != nil }) { $0.groupId }
        groupSortBaselines = Dictionary(
            workspaceGroups.filter(\.keepsSortedByName).map { group in
                (group.id, sortBaseline(of: membersByGroupId[group.id] ?? [], in: group))
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Sorts every group that has the option on the next time the order is
    /// normalized, because its workspaces were all opened again.
    public func sortKeptWorkspaceGroupsOnNextNormalization() {
        groupSortBaselines.removeAll()
    }

    // MARK: Settling the order

    /// The group's members in the order they belong in: the header, the pinned
    /// ones and the rest.
    ///
    /// With the option on, this sorts them if something that decides their
    /// places changed. It turns the option off instead if the members are in
    /// another order than before a reorder by hand.
    func settledMembers(_ members: [Tab], of group: WorkspaceGroup) -> [Tab] {
        let ordered = anchorFirst(members, anchorId: group.anchorWorkspaceId)
        guard group.keepsSortedByName else { return ordered }
        if wasReorderedByHand(ordered, in: group) {
            if let index = workspaceGroups.firstIndex(where: { $0.id == group.id }) {
                workspaceGroups[index].keepsSortedByName = false
            }
            return ordered
        }
        let current = sortBaseline(of: ordered, in: group)
        let isSettled = groupSortBaselines[group.id].map { !$0.needsSorting(for: current) } ?? false
        groupSortBaselines[group.id] = current
        let settled = isSettled ? ordered : sortedByName(ordered, anchorId: group.anchorWorkspaceId)
        if manualReorderStartOrders[group.id] != nil {
            // A second pass in the same reorder must not take this sort for the user's.
            manualReorderStartOrders[group.id] = settled.map(\.id)
        }
        return settled
    }

    /// Settles the order of one group that has the option on.
    ///
    /// - Returns: The workspaces that moved. Nothing is published if there are none.
    func settleGroupOrder(groupId: UUID) -> [UUID] {
        guard let group = workspaceGroups.first(where: { $0.id == groupId }),
              group.keepsSortedByName else { return [] }
        return arrangeMembers(of: group) { settledMembers($0, of: group) }
    }

    /// Sorts one group by name whether or not it has the option on.
    ///
    /// - Returns: The workspaces that moved. Nothing is published if there are none.
    func sortGroup(groupId: UUID) -> [UUID] {
        guard let group = workspaceGroups.first(where: { $0.id == groupId }) else { return [] }
        guard !group.keepsSortedByName else {
            groupSortBaselines[groupId] = nil
            return settleGroupOrder(groupId: groupId)
        }
        return arrangeMembers(of: group) { sortedByName($0, anchorId: group.anchorWorkspaceId) }
    }

    /// Whether the workspace is in a group that has the option on.
    func isInGroupKeptSorted(_ workspaceId: UUID) -> Bool {
        guard let groupId = tabsById[workspaceId]?.groupId else { return false }
        return workspaceGroups.contains { $0.id == groupId && $0.keepsSortedByName }
    }

    /// Puts the group's members in the order that `arrange` returns, in the
    /// places the group has in `tabs` now.
    ///
    /// The places need not be next to each other: moving a tab to a new workspace
    /// can leave that workspace between the members. It stays where it is.
    ///
    /// Does nothing while a member is above the header, as a workspace that is
    /// being restored can be. Sorting would put the header into that place, and
    /// the whole group would follow it there. The normalization at the end of the
    /// restore settles the order instead.
    private func arrangeMembers(of group: WorkspaceGroup, _ arrange: ([Tab]) -> [Tab]) -> [UUID] {
        let members = tabs.filter { $0.groupId == group.id }
        guard members.first?.id == group.anchorWorkspaceId else { return [] }
        let arranged = arrange(members)
        let movedIds = zip(members, arranged).filter { $0.0.id != $0.1.id }.map(\.1.id)
        guard !movedIds.isEmpty else { return [] }
        var next = arranged.makeIterator()
        replaceTabs { $0.map { tab in tab.groupId == group.id ? next.next() ?? tab : tab } }
        return movedIds
    }

    /// Sorts the way Finder does. Workspaces with equal names keep their order.
    private func sortedByName(_ members: [Tab], anchorId: UUID) -> [Tab] {
        let sorted = members.enumerated().sorted { lhs, rhs in
            switch lhs.element.title.localizedStandardCompare(rhs.element.title) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.offset < rhs.offset
            }
        }
        return anchorFirst(sorted.map(\.element), anchorId: anchorId)
    }

    private func sortBaseline(of members: [Tab], in group: WorkspaceGroup) -> WorkspaceGroupSortBaseline {
        WorkspaceGroupSortBaseline(
            anchorId: group.anchorWorkspaceId,
            members: Dictionary(
                members.filter { $0.id != group.anchorWorkspaceId }.map {
                    ($0.id, .init(isPinned: $0.isPinned, customTitle: $0.customTitle))
                },
                uniquingKeysWith: { first, _ in first }
            )
        )
    }

    /// Forgets workspaces that left the window, so that one that comes back
    /// under the same id counts as joining.
    func forgetSortBaselines(ofWorkspacesNotIn tabsById: [UUID: Tab]) {
        guard !groupSortBaselines.isEmpty else { return }
        for (groupId, baseline) in groupSortBaselines
            where baseline.members.keys.contains(where: { tabsById[$0] == nil }) {
            groupSortBaselines[groupId]?.members = baseline.members.filter { tabsById[$0.key] != nil }
        }
    }

    /// Forgets groups that are gone or have the option off.
    func forgetSortBaselines(ofGroupsNotKeptSortedIn groups: [WorkspaceGroup]) {
        guard !groupSortBaselines.isEmpty else { return }
        let keptIds = Set(groups.filter(\.keepsSortedByName).map(\.id))
        groupSortBaselines = groupSortBaselines.filter { keptIds.contains($0.key) }
    }

    // MARK: Reorders by hand

    /// Starts a reorder that a person or a script asked for. Calls can nest, and
    /// each needs a matching ``endManualReorder()``.
    func beginManualReorder() {
        manualReorderDepth += 1
        guard manualReorderDepth == 1 else { return }
        for group in workspaceGroups where group.keepsSortedByName {
            let members = tabs.filter { $0.groupId == group.id }
            manualReorderStartOrders[group.id] = anchorFirst(
                members, anchorId: group.anchorWorkspaceId
            ).map(\.id)
        }
    }

    /// Ends what ``beginManualReorder()`` started.
    func endManualReorder() {
        manualReorderDepth -= 1
        if manualReorderDepth == 0 { manualReorderStartOrders.removeAll() }
    }

    /// Compares only the members from before the reorder that are still in the
    /// group, so dragging a workspace in or out does not count.
    private func wasReorderedByHand(_ members: [Tab], in group: WorkspaceGroup) -> Bool {
        guard let startOrder = manualReorderStartOrders[group.id] else { return false }
        let startIds = Set(startOrder)
        let currentOrder = members.map(\.id).filter { startIds.contains($0) }
        let currentIds = Set(currentOrder)
        return startOrder.filter { currentIds.contains($0) } != currentOrder
    }
}
