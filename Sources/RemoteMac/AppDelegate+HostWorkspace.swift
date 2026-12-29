import Foundation

/// Fork: new workspaces in a group that follows a paired host. Every way to make one comes here first.
extension AppDelegate {
    /// Starts making the workspace on the host. What goes wrong is said in the selected workspace.
    ///
    /// - Returns: False when the group follows no host group that is still there. Its new workspaces are local.
    func startWorkspaceOnHost(inFollowedGroup groupID: UUID, of manager: TabManager) -> Bool {
        guard let starter = hostWorkspaceStarter(inFollowedGroup: groupID, of: manager) else { return false }
        starter.start(inFollowedGroup: groupID, of: manager)
        return true
    }

    /// The same for the group of the selected workspace, if it is in one.
    func startWorkspaceOnHost(inSelectedGroupOf manager: TabManager) -> Bool {
        guard let groupID = manager.selectedWorkspace?.groupId else { return false }
        return startWorkspaceOnHost(inFollowedGroup: groupID, of: manager)
    }

    /// What makes this group's new workspaces, or nil when they are local.
    func hostWorkspaceStarter(
        inFollowedGroup groupID: UUID, of manager: TabManager
    ) -> RemoteMacGroupWorkspaceStarter? {
        guard let follows = manager.workspaceGroups.first(where: { $0.id == groupID })?.follows else { return nil }
        let starter = SurfaceCatalog.shared.pairedMacs?.groupWorkspaces ?? remoteMacController.hosts.groupWorkspaces
        return starter.isStillThere(follows) ? starter : nil
    }
}
