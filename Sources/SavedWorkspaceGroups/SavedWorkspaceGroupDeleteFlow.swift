import AppKit
import CmuxWorkspaces

/// Deletes an open group, and its saved copy if it has one, with the dialogs that this needs.
@MainActor
struct SavedWorkspaceGroupDeleteFlow {
    let controller: SavedWorkspaceGroupController
    let prompts: any SavedWorkspaceGroupPrompting

    /// Asks if needed, deletes, and says so if the copy that the question named is still there.
    ///
    /// The question and the closing are done before this returns. The question
    /// blocks, and the main queue would stop behind it if a task asked it.
    ///
    /// - Parameter confirmation: The group as it was when Delete Group was chosen.
    /// - Returns: The rest of the work, or `nil` if there is none.
    @discardableResult
    func run(
        confirmation: WorkspaceGroupDeletionConfirmation, in manager: TabManager, window: NSWindow?
    ) -> Task<Void, Never>? {
        let groupId = confirmation.groupId
        var confirmation = confirmation
        var deletesSavedCopy: Bool
        while true {
            deletesSavedCopy = controller.isSaved(groupId: groupId, in: manager)
            let isPinned = manager.workspaceGroups.first { $0.id == groupId }?.isPinned ?? false
            if deletesSavedCopy || isPinned || confirmation.containedWorkspaceCount > 0 {
                guard prompts.confirmDeleteGroup(
                    name: confirmation.groupName, memberCount: confirmation.containedWorkspaceCount,
                    deletesSavedCopy: deletesSavedCopy,
                    remoteNote: RemoteMacGroupDeletionNote(
                        workspaces: manager.savedGroupMembers(of: confirmation), catalog: .shared
                    ).text
                ) else { return nil }
            }
            // A save can finish while the question is up. Nobody agreed to delete that copy.
            if deletesSavedCopy || !controller.isSaved(groupId: groupId, in: manager) { break }
            confirmation = manager.workspaceGrouping.deletionConfirmation(groupId: groupId) ?? confirmation
        }

        do {
            let (closedCount, rest) = try runWithoutAsking(confirmation: confirmation, in: manager, window: window)
            if let rest { return rest }
            guard deletesSavedCopy, closedCount > 0 else { return nil }
            // The group ended behind the question, for example by Ungroup, so its copy was kept.
            return Task {
                guard await controller.isSaved(id: groupId) else { return }
                await prompts.show(SavedWorkspaceGroupMessage(copyLeftByDeleteGroup: nil), in: window)
            }
        } catch {
            let message = SavedWorkspaceGroupMessage(deleteGroupError: error)
            return Task { await prompts.show(message, in: window) }
        }
    }

    /// Deletes without a question, and says so if the copy could not be deleted.
    ///
    /// The closing is done before this returns.
    ///
    /// - Returns: How many workspaces closed, and the rest of the work, or `nil`
    ///   in its place if there was no copy to delete.
    /// - Throws: ``SavedWorkspaceGroupError/alreadyInProgress``. Nothing has closed then.
    func runWithoutAsking(
        confirmation: WorkspaceGroupDeletionConfirmation, in manager: TabManager, window: NSWindow?
    ) throws(SavedWorkspaceGroupError) -> (closedCount: Int, rest: Task<Void, Never>?) {
        let (closedCount, copyDeletion) = try controller.deleteGroup(confirmed: confirmation, in: manager)
        guard let copyDeletion else { return (closedCount, nil) }
        return (closedCount, Task {
            guard let error = await copyDeletion.value else { return }
            await prompts.show(SavedWorkspaceGroupMessage(copyLeftByDeleteGroup: error), in: window)
        })
    }
}
