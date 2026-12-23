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
    /// - Returns: Whether the session file was written.
    func persistSession() async -> Bool
}
