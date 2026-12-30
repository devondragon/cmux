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
    /// A write that fails is not reported, because the next autosave tries again.
    ///
    /// - Parameter workspaces: Workspaces whose restored scrollback must survive a
    ///   crash from now on. The session file alone does not hold it.
    func persistSession(keepingScrollbackOf workspaces: [Workspace]) async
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
    /// Runs the work while nothing else opens or closes something because of these paired Macs.
    ///
    /// It waits for what is under way, for example for the workspaces of a group that is just being opened.
    /// What comes up during the work runs after it, and then looks at what the work changed.
    ///
    /// - Parameter hostIDs: The paired Macs, as in ``FollowedGroup/hostID``.
    func inTurn<Value: Sendable>(
        ofHosts hostIDs: Set<String>, _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value
}

extension SavedWorkspaceGroupHosting {
    /// Runs the work at once, because nothing follows another Mac here.
    func inTurn<Value: Sendable>(
        ofHosts hostIDs: Set<String>, _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        try await work()
    }
}
