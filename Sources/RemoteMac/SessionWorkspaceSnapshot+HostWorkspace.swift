import CmuxSurfaceCatalogModel
import CmuxWorkspaces

extension SessionWorkspaceSnapshot {
    /// Fork: the workspace of a paired host that this one is a view of, or nil when it has something else too,
    /// such as a shell of this Mac, a tab in its Dock, or a tab of a third machine.
    ///
    /// - Parameter hostID: The host, as in `FollowedGroup.hostID`.
    func hostWorkspaceIfOnlyAView(on hostID: String) -> String? {
        let records = surfaceProjections ?? []
        guard let shown = records.first?.remoteWorkspaceID, dock?.panels.isEmpty != false, records.allSatisfy({
            $0.resource.machine.pairedHostID?.hex == hostID && $0.remoteWorkspaceID == shown
        }) else { return nil }
        let views = Set(records.map(\.panelID))
        return panels.allSatisfy { views.contains($0.id) } ? shown : nil
    }
}

extension [SessionWorkspaceSnapshot] {
    /// Fork: leaves out views of host workspaces whose view is in the open group already.
    ///
    /// A saved workspace that didn't open stays in the copy, and the follower opens the host's version. With
    /// both, the group would show the same workspace twice the next time.
    ///
    /// - Parameters:
    ///   - open: What the workspaces of the open group have of the host. One that only has a tab of a host's
    ///     workspace replaces no view of it.
    ///   - follows: What the open group follows. Nothing is left out for an ordinary one.
    func leavingOutViews(
        alreadyIn open: (_ hostID: String) -> [HostWorkspaceContents], of follows: FollowedGroup?
    ) -> Self {
        guard let hostID = follows?.hostID, !isEmpty else { return self }
        let shown = Set(open(hostID).compactMap(\.view))
        return filter { $0.hostWorkspaceIfOnlyAView(on: hostID).map { !shown.contains($0) } ?? true }
    }
}
