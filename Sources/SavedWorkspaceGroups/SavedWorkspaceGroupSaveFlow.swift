import AppKit

/// Saves an open group, and shows a message if something was not saved.
@MainActor
final class SavedWorkspaceGroupSaveFlow {
    private let controller: SavedWorkspaceGroupController
    private let prompts: any SavedWorkspaceGroupPrompting
    /// Groups with a save running or its message up, so a second click does nothing.
    private var groupsInProgress: Set<UUID> = []

    init(controller: SavedWorkspaceGroupController, prompts: any SavedWorkspaceGroupPrompting) {
        self.controller = controller
        self.prompts = prompts
    }

    func run(groupId: UUID, in manager: TabManager, window: NSWindow?) async {
        guard groupsInProgress.insert(groupId).inserted else { return }
        defer { groupsInProgress.remove(groupId) }

        let message: SavedWorkspaceGroupMessage?
        do {
            message = .init(saveResult: try await controller.save(groupId: groupId, in: manager))
        } catch {
            message = .init(saveError: error)
        }
        if let message { await prompts.show(message, in: window) }
    }
}
