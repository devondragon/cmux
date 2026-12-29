import AppKit

/// Fork: a window that was made because there was none for a paired host's workspaces.
///
/// Every new window starts with a local workspace, which nobody asked for here. It closes again, and so does the
/// window if nothing opens in it, but only when the user can't have done anything there. The window is on screen
/// while the host takes its time, so the user can start something in it and go somewhere else.
@MainActor
final class RemoteMacNewWindow: NSObject {
    let manager: TabManager
    private let windows: any RemoteMacWindows
    private let firstWorkspace: UUID?
    /// Whether it was the key window at any time, or showed another sign that someone has used it. Nobody can
    /// have typed in it before it was key.
    private var wasUsed: Bool

    /// Makes the window. Nil when the app can't.
    init?(in windows: any RemoteMacWindows) {
        guard let new = windows.make() else { return nil }
        manager = new.manager
        self.windows = windows
        firstWorkspace = new.manager.tabs.first?.id
        // Without its window, nobody would hear of it.
        wasUsed = new.window?.isKeyWindow ?? true
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: new.window
        )
    }

    @objc private func becameKey() {
        wasUsed = true
    }

    /// Returns the first workspace, as long as nobody has used it.
    private func unusedFirstWorkspace() -> Workspace? {
        guard let first = manager.tabs.first(where: { $0.id == firstWorkspace }) else { return nil }
        // A script can run a command or open a tab there while another window is the key window. Asking whether
        // closing needs a question doesn't help, because it always does until a new shell has its first prompt.
        if first.panels.count != 1 || first.panelShellActivityStates.values.contains(.commandRunning) { wasUsed = true }
        return wasUsed ? nil : first
    }

    /// Closes the first workspace once another one is selected. Call it before the window gets the focus.
    func closeFirstWorkspace() {
        guard let first = unusedFirstWorkspace(), manager.tabs.count > 1, manager.selectedTabId != first.id else { return }
        manager.closeWorkspace(first, recordHistory: false)
    }

    /// Call it when the opening is over. A window in which nothing opened goes away again.
    func finish() {
        if manager.tabs.count == 1, unusedFirstWorkspace() != nil {
            windows.close(manager)
        } else {
            closeFirstWorkspace()
        }
    }
}
