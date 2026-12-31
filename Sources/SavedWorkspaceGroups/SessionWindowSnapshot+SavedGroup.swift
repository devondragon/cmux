import CmuxWorkspaces
import Foundation

extension SessionWindowSnapshot: SavedWorkspaceGroupContents {
    func describesGroup(_ id: UUID) -> Bool {
        tabManager.workspaceGroups?.map(\.id) == [id]
    }

    var workspaceSummaries: [SavedWorkspaceSummary] {
        tabManager.workspaces.map(\.savedGroupSummary)
    }

    var followedGroup: FollowedGroup? { tabManager.workspaceGroups?.first?.follows }
}

extension SessionWindowSnapshot {
    /// Describes one window that holds several saved groups in order.
    ///
    /// The size and position come from the first group whose window closed with
    /// it. The first group that has workspaces decides which one is selected.
    ///
    /// - Returns: `nil` if there are no plans.
    @MainActor
    init?(joining plans: [SavedWorkspaceGroupOpenPlan]) {
        let framed = plans.first { $0.copy.closedItsWindow }
        guard let base = framed ?? plans.first else { return nil }
        self = base.copy.snapshot
        windowId = nil
        dock = nil
        if framed == nil {
            frame = nil
            display = nil
            configFrames = nil
        }
        var joined = SessionTabManagerSnapshot(selectedWorkspaceIndex: nil, workspaces: [], workspaceGroups: [])
        for plan in plans {
            if joined.selectedWorkspaceIndex == nil, let index = plan.contents.savedGroupSelectionIndex {
                joined.selectedWorkspaceIndex = joined.workspaces.count + index
            }
            joined.workspaces += plan.contents.workspaces
            joined.workspaceGroups? += plan.contents.workspaceGroups ?? []
        }
        tabManager = joined
    }
}

extension SessionWindowSnapshot {
    /// Returns what belongs in Recently Closed after groups of this window were saved.
    ///
    /// A workspace of such a group that was not saved stays, outside its group,
    /// so reopening the window does not bring the group back half empty.
    ///
    /// - Parameter saved: The ids of the workspaces that were saved, by group.
    ///   Empty if none were, and the window then stays as it is.
    /// - Returns: `nil` if nothing is left, or if the window had no workspaces to begin with.
    func leavingOutSavedGroups(_ saved: [UUID: Set<UUID>]) -> SessionWindowSnapshot? {
        guard !saved.isEmpty else { return tabManager.workspaces.isEmpty ? nil : self }
        let keptIndices = tabManager.workspaces.indices.filter { index in
            let workspace = tabManager.workspaces[index]
            guard let groupId = workspace.groupId, let id = workspace.workspaceId else { return true }
            return saved[groupId]?.contains(id) != true
        }
        var rest = self
        rest.tabManager.workspaces = keptIndices.map { index in
            var workspace = tabManager.workspaces[index]
            if let groupId = workspace.groupId, saved[groupId] != nil { workspace.groupId = nil }
            return workspace
        }
        rest.tabManager.selectedWorkspaceIndex = tabManager.selectedWorkspaceIndex.flatMap {
            keptIndices.firstIndex(of: $0)
        }
        let groups = (tabManager.workspaceGroups ?? []).filter { saved[$0.id] == nil }
        rest.tabManager.workspaceGroups = groups.isEmpty ? nil : groups
        if rest.dock?.panels.isEmpty == true { rest.dock = nil }
        return rest.tabManager.workspaces.isEmpty && groups.isEmpty && rest.dock == nil ? nil : rest
    }

    /// Returns a copy without the records of host groups that are followed already.
    ///
    /// - Parameter followed: What the open groups follow, in all windows.
    func leavingOutSecondFollowers(of followed: [FollowedGroup]) -> SessionWindowSnapshot {
        var window = self
        window.tabManager.workspaceGroups = tabManager.workspaceGroups?.map { group in
            guard let follows = group.follows, followed.contains(where: follows.followsSameGroup) else { return group }
            var group = group
            group.follows = nil
            return group
        }
        return window
    }

    /// Returns a copy in which these groups do not follow their saved copy.
    func ignoringSavedCopies(of ids: Set<UUID>) -> SessionWindowSnapshot {
        var window = self
        window.tabManager.workspaceGroups = tabManager.workspaceGroups?.map { group in
            guard ids.contains(group.id) else { return group }
            var group = group
            group.ignoresSavedCopy = true
            return group
        }
        return window
    }
}
