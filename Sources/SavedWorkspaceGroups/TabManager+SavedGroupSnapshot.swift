import CmuxWorkspaces
import Foundation

/// A saved workspace group whose contents are a window holding only that group.
typealias SavedSidebarGroup = SavedWorkspaceGroup<SessionWindowSnapshot>

extension TabManager {
    /// Captures a group and its workspaces, with scrollback.
    ///
    /// - Parameters:
    ///   - group: The group to capture.
    ///   - members: The workspaces to capture, in sidebar order.
    ///   - keptWorkspaces: Workspaces from an earlier saved copy, added after `members`.
    ///   - resumeIndexes: The agents and resumable commands that are running now.
    func savedGroupSnapshot(
        of group: WorkspaceGroup,
        members: [Workspace],
        keeping keptWorkspaces: [SessionWorkspaceSnapshot],
        resumeIndexes: ProcessDetectedResumeIndexes
    ) -> SessionTabManagerSnapshot {
        flushPendingPanelTitleUpdatesForWorkspaceSnapshot()
        let workspaces = members.map {
            $0.sessionSnapshot(
                includeScrollback: true,
                restorableAgentIndex: resumeIndexes.restorableAgentIndex,
                surfaceResumeBindingIndex: resumeIndexes.surfaceResumeBindingIndex
            )
        } + keptWorkspaces
        return SessionTabManagerSnapshot(
            selectedWorkspaceIndex: members.firstIndex { $0.id == selectedTabId },
            workspaces: workspaces,
            workspaceGroups: [
                SessionWorkspaceGroupSnapshot(
                    id: group.id,
                    name: group.name,
                    isCollapsed: group.isCollapsed,
                    anchorWorkspaceId: group.anchorWorkspaceId,
                    anchorMemberIndex: members.firstIndex { $0.id == group.liveAnchorWorkspaceId },
                    anchorIsEmpty: workspaces.isEmpty ? true : nil,
                    isPinned: group.isPinned,
                    customColor: group.customColor,
                    iconSymbol: group.iconSymbol,
                    externalID: group.externalID,
                    anchorWorkspaceProvenance: group.anchorWorkspaceProvenance.rawValue
                ),
            ]
        )
    }
}
