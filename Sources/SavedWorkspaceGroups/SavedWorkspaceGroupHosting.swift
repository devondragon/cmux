import Foundation

/// The window and session work that ``SavedWorkspaceGroupController`` needs from the app.
@MainActor
protocol SavedWorkspaceGroupHosting: AnyObject {
    /// Finds the agents and resumable commands that are running now.
    func loadResumeIndexes() async -> ProcessDetectedResumeIndexes
    /// Whether the manager's window can go away: another main window is open,
    /// and this one has no tabs in its own Dock.
    func canCloseWindow(owning manager: TabManager) -> Bool
    /// Closes the manager's window without adding it to Recently Closed.
    func closeWindow(owning manager: TabManager) -> Bool
    /// Describes the manager's window without its workspaces or Dock.
    ///
    /// - Parameter keepingFrame: Whether to include the window's size and position.
    func windowShell(for manager: TabManager, keepingFrame: Bool) -> SessionWindowSnapshot
    /// Writes the app session and waits until it is on disk.
    ///
    /// - Parameter workspaces: Workspaces whose restored scrollback must survive a
    ///   crash from now on. The session file alone does not hold it.
    /// - Returns: What was written, or `nil` if the session or the scrollback was
    ///   not. The session holds a limited number of windows, so an open window can
    ///   be missing from it.
    func persistSession(keepingScrollbackOf workspaces: [Workspace]) async -> AppSessionSnapshot?
    /// The managers of every open main window.
    func liveManagers() -> [TabManager]
    /// Opens a window with the snapshot's workspaces. Ids that are in use in
    /// another window are replaced.
    ///
    /// - Returns: The window's manager and, for each of its tabs in order, the
    ///   new panel ids by saved id. `nil` if the window did not open.
    func openWindow(
        _ snapshot: SessionWindowSnapshot, activate: Bool
    ) -> (manager: TabManager, panelIdsByWorkspace: [[UUID: UUID]])?
    /// Brings the manager's window to the front.
    func activate(_ manager: TabManager)
}
