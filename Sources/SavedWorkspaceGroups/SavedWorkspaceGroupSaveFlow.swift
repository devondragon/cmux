import AppKit

/// Saves an open group, and shows a message if something was not saved.
@MainActor
struct SavedWorkspaceGroupSaveFlow {
    let controller: SavedWorkspaceGroupController
    let prompts: any SavedWorkspaceGroupPrompting

    func run(groupId: UUID, in manager: TabManager, window: NSWindow?) async {
        let message: SavedWorkspaceGroupMessage?
        do {
            message = .init(saveResult: try await controller.save(groupId: groupId, in: manager))
        } catch {
            message = .init(closeError: error)
        }
        if let message { await prompts.show(message, in: window) }
    }
}
