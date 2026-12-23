import CmuxWorkspaces
import Foundation

/// What a saved copy was built from. If it still matches after the write, the
/// group can close without losing anything.
struct SavedWorkspaceGroupCloseState: Equatable {
    let group: WorkspaceGroup
    let confirmation: WorkspaceGroupDeletionConfirmation
    /// Every workspace in the window, in sidebar order.
    let windowWorkspaceIds: [UUID]
    /// The tabs of each member, including its Dock.
    let panelIdsByMember: [UUID: Set<UUID>]
    let busyPanelIds: Set<UUID>
    let unsavableWorkspaceIds: Set<UUID>
    let closesWindow: Bool
    /// What the user can edit in the members that are saved, from
    /// ``TabManager/savedGroupContents(of:resumeIndexes:)``.
    let contents: Data
}
