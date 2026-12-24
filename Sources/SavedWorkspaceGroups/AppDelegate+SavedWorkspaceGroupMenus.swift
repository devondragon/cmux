import AppKit
import CmuxWorkspaces

/// What the menus, the command palette and the shortcut call.
extension AppDelegate {
    /// Whether the menus offer Save Group: the group is open here and not saved.
    ///
    /// Everything this reads can be observed. The File menu and the SwiftUI
    /// header menu are updated only when something that they observed changes.
    func canSaveWorkspaceGroup(groupId: UUID, in manager: TabManager) -> Bool {
        manager.workspaceGroups.contains { $0.id == groupId }
            && !savedWorkspaceGroupController.isSaved(groupId: groupId, in: manager)
    }

    /// Saves an open group without closing it, and says which workspaces cannot be saved.
    func saveWorkspaceGroup(groupId: UUID, in manager: TabManager) {
        let window = windowId(for: manager).flatMap { windowForMainWindowId($0) }
        Task { await savedWorkspaceGroupSaveFlow.run(groupId: groupId, in: manager, window: window) }
    }

    /// Whether ``saveSelectedWorkspaceGroup(preferredWindow:)`` has a group to save.
    func canSaveSelectedWorkspaceGroup(preferredWindow: NSWindow?) -> Bool {
        guard let manager = savedWorkspaceGroupTarget(preferredWindow: preferredWindow),
              let groupId = manager.selectedWorkspace?.groupId else { return false }
        return canSaveWorkspaceGroup(groupId: groupId, in: manager)
    }

    /// Saves the selected workspace's group.
    ///
    /// - Returns: `false` when the selected workspace is not in a group, or the group is already saved.
    @discardableResult
    func saveSelectedWorkspaceGroup(preferredWindow: NSWindow?) -> Bool {
        guard canSaveSelectedWorkspaceGroup(preferredWindow: preferredWindow),
              let manager = savedWorkspaceGroupTarget(preferredWindow: preferredWindow),
              let groupId = manager.selectedWorkspace?.groupId else { return false }
        saveWorkspaceGroup(groupId: groupId, in: manager)
        return true
    }

    /// Closes a group into a saved copy, asking first when that stops or loses something.
    func closeAndSaveWorkspaceGroup(groupId: UUID, in manager: TabManager) {
        let window = windowId(for: manager).flatMap { windowForMainWindowId($0) }
        Task { await savedWorkspaceGroupCloseFlow.run(groupId: groupId, in: manager, window: window) }
    }

    /// Deletes a group and its saved copy, asking first if that closes more than its header or deletes a copy.
    ///
    /// - Parameter confirmation: The group as it was when Delete Group was chosen.
    func deleteWorkspaceGroup(_ confirmation: WorkspaceGroupDeletionConfirmation, in manager: TabManager) {
        let window = windowId(for: manager).flatMap { windowForMainWindowId($0) }
        SavedWorkspaceGroupDeleteFlow(controller: savedWorkspaceGroupController, prompts: SavedWorkspaceGroupDialogs())
            .run(confirmation: confirmation, in: manager, window: window)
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
