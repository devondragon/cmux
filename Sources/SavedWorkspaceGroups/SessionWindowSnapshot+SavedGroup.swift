import CmuxWorkspaces
import Foundation

extension SessionWindowSnapshot: SavedWorkspaceGroupContents {
    func describesGroup(_ id: UUID) -> Bool {
        tabManager.workspaceGroups?.map(\.id) == [id]
    }

    var workspaceSummaries: [SavedWorkspaceSummary] {
        tabManager.workspaces.map(\.savedGroupSummary)
    }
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
