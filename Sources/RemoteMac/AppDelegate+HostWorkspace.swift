import AppKit

/// Fork: new workspaces in a group that follows a paired host. Every way to make one comes here first.
extension AppDelegate {
    /// Starts making the workspace on the host. What goes wrong is said in the selected workspace.
    ///
    /// A key that is held down starts only one. Nothing appears until the host answers, so the user may hold it
    /// for a while, and each repeat would be a shell on the other Mac.
    ///
    /// - Parameter event: What the user did, if the caller knows. Otherwise it is what the app is handling now,
    ///   for example the key of a menu item.
    /// - Returns: False when the group follows no host group that is still there. Its new workspaces are local.
    func startWorkspaceOnHost(inFollowedGroup groupID: UUID, of manager: TabManager, event: NSEvent? = nil) -> Bool {
        guard let starter = hostWorkspaceStarter(inFollowedGroup: groupID, of: manager) else { return false }
        // Return held in the command palette chooses New Workspace once its results are there, and closes the palette.
        let isReturn = { (key: NSEvent) in
            key.keyCode == 36 && key.modifierFlags.isDisjoint(with: [.command, .control, .option])
        }
        if let event = event ?? NSApp.currentEvent, event.type == .keyDown, event.isARepeat, !isReturn(event) { return true }
        starter.start(inFollowedGroup: groupID, of: manager)
        return true
    }

    /// The same for the group of the selected workspace, if it is in one.
    func startWorkspaceOnHost(inSelectedGroupOf manager: TabManager, event: NSEvent?) -> Bool {
        guard let groupID = manager.selectedWorkspace?.groupId else { return false }
        return startWorkspaceOnHost(inFollowedGroup: groupID, of: manager, event: event)
    }

    /// Whether New Workspace makes the workspace on a host, because of the selected workspace's group. The File menu
    /// offers New Local Workspace then.
    func makesNewWorkspaceOnHost(in manager: TabManager) -> Bool {
        guard let groupID = manager.selectedWorkspace?.groupId else { return false }
        return hostWorkspaceStarter(inFollowedGroup: groupID, of: manager) != nil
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
