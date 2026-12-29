import Foundation

/// Fork: a window that was made because there was none for a paired host's workspaces.
///
/// Every new window starts with a local workspace, which nobody asked for here.
@MainActor
struct RemoteMacNewWindow {
    let manager: TabManager
    private let windows: any RemoteMacWindows
    private let firstWorkspace: UUID?

    /// Makes the window. Nil when the app can't.
    init?(in windows: any RemoteMacWindows) {
        guard let manager = windows.make()?.manager else { return nil }
        self.manager = manager
        self.windows = windows
        firstWorkspace = manager.tabs.first?.id
    }

    /// Closes the first workspace as soon as another one is selected. The user keeps it by selecting it.
    func closeFirstWorkspace() {
        guard manager.tabs.count > 1, manager.selectedTabId != firstWorkspace,
              let first = manager.tabs.first(where: { $0.id == firstWorkspace }) else { return }
        manager.closeWorkspace(first, recordHistory: false)
    }

    /// Call it when the opening is over. A window in which nothing opened goes away again.
    func finish() {
        if manager.tabs.map(\.id) == [firstWorkspace], manager.tabs[0].panels.count == 1 {
            windows.close(manager)
        } else {
            closeFirstWorkspace()
        }
    }
}
