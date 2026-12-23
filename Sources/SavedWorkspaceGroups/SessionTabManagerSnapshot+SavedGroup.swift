import CmuxWorkspaces
import Foundation

/// These read a snapshot that holds a single workspace group and nothing else.
extension SessionTabManagerSnapshot {
    /// The workspace to select after opening: the one that was selected, then
    /// the anchor, then the first.
    var savedGroupSelectionIndex: Int? {
        [selectedWorkspaceIndex, workspaceGroups?.first?.anchorMemberIndex, 0]
            .compactMap { $0 }
            .first { workspaces.indices.contains($0) }
    }

    /// Returns a copy with only the workspaces at `indices`, which are in ascending order.
    ///
    /// The selected workspace and the anchor keep pointing at the same
    /// workspaces. When one of them is left out, opening picks another.
    func keepingSavedGroupWorkspaces(at indices: [Int]) -> SessionTabManagerSnapshot {
        var kept = self
        kept.workspaces = indices.map { workspaces[$0] }
        kept.selectedWorkspaceIndex = selectedWorkspaceIndex.flatMap { indices.firstIndex(of: $0) }
        kept.workspaceGroups = workspaceGroups?.map { group in
            guard let anchorIndex = group.anchorMemberIndex else { return group }
            var group = group
            group.anchorMemberIndex = indices.firstIndex(of: anchorIndex)
            if group.anchorMemberIndex == nil {
                group.anchorWorkspaceId = nil
                group.anchorWorkspaceProvenance = WorkspaceGroupAnchorProvenance.user.rawValue
            }
            return group
        }
        return kept
    }
}
