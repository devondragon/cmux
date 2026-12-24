import AppKit

/// Closes a group into a saved copy, with the dialogs that this needs.
@MainActor
final class SavedWorkspaceGroupCloseFlow {
    private let controller: SavedWorkspaceGroupController
    private let prompts: any SavedWorkspaceGroupPrompting
    /// Groups with a dialog up or a close running, so a second click does nothing.
    private var groupsInProgress: Set<UUID> = []

    init(controller: SavedWorkspaceGroupController, prompts: any SavedWorkspaceGroupPrompting) {
        self.controller = controller
        self.prompts = prompts
    }

    /// Asks when closing would stop or lose something, then closes the group.
    ///
    /// If the group changes behind the dialog, the dialog comes back with what is true now.
    func run(groupId: UUID, in manager: TabManager, window: NSWindow?) async {
        guard groupsInProgress.insert(groupId).inserted else { return }
        defer { groupsInProgress.remove(groupId) }

        var approval = SavedWorkspaceGroupCloseApproval.none
        while true {
            do {
                _ = try await controller.close(groupId: groupId, in: manager, approval: approval)
                return
            } catch SavedWorkspaceGroupError.needsConfirmation(let review) {
                // Nothing was saved or closed.
                guard await prompts.confirmClose(review, in: window) else { return }
                approval = .reviewed(review)
            } catch {
                if let message = SavedWorkspaceGroupMessage(closeError: error) {
                    await prompts.show(message, in: window)
                }
                return
            }
        }
    }
}
