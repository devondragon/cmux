import AppKit

/// What the menus, the command palette and the shortcut call.
extension AppDelegate {
    /// Closes a group into a saved copy, asking first when that stops or loses something.
    func closeAndSaveWorkspaceGroup(groupId: UUID, in manager: TabManager) {
        let window = windowId(for: manager).flatMap { windowForMainWindowId($0) }
        Task { await savedWorkspaceGroupCloseFlow.run(groupId: groupId, in: manager, window: window) }
    }

    /// Whether ``closeAndSaveSelectedWorkspaceGroup(preferredWindow:)`` has a group to close.
    func canCloseAndSaveSelectedWorkspaceGroup(preferredWindow: NSWindow?) -> Bool {
        savedWorkspaceGroupTarget(preferredWindow: preferredWindow)?.selectedWorkspace?.groupId != nil
    }

    /// Closes the selected workspace's group into a saved copy.
    ///
    /// - Returns: `false` when the selected workspace is not in a group.
    @discardableResult
    func closeAndSaveSelectedWorkspaceGroup(preferredWindow: NSWindow?) -> Bool {
        guard let manager = savedWorkspaceGroupTarget(preferredWindow: preferredWindow),
              let groupId = manager.selectedWorkspace?.groupId else { return false }
        closeAndSaveWorkspaceGroup(groupId: groupId, in: manager)
        return true
    }

    /// Shows the list of saved groups.
    func showOpenSavedWorkspaceGroupPicker(preferredWindow: NSWindow?) {
        savedWorkspaceGroupPicker.show(target: savedWorkspaceGroupTarget(preferredWindow: preferredWindow))
    }

    private func savedWorkspaceGroupTarget(preferredWindow: NSWindow?) -> TabManager? {
        contextForMainWindow(preferredWindow)?.tabManager ?? activeTabManagerForCommands()
    }
}
