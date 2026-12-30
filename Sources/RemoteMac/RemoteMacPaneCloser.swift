import CmuxSurfaceCatalogModel
import Foundation

/// Fork: closes what this Mac shows of a paired host. Nothing closes on the host, also while it is connected,
/// because no pane counts as closed by the user.
@MainActor
struct RemoteMacPaneCloser {
    let catalog: SurfaceCatalog
    /// The host in the catalog.
    let machine: SurfaceMachineID

    /// Closes all panes of the host, and the workspaces that this leaves empty. A pinned one stays, with a shell.
    func closeAll(in workspaces: [Workspace]) {
        close(shownPanes + workspaces.flatMap { reservedPanes(in: $0) }, hostClosedThem: false)
        for workspace in workspaces { forgetView(in: workspace) }
    }

    /// Closes the panes of a workspace that the host closed, and the workspace here if that leaves it empty.
    ///
    /// Nothing goes to Recently Closed, because the user closed nothing. Reopened, it would only wait for
    /// terminals that are gone.
    func close(_ remoteWorkspaceID: String, in workspace: Workspace) {
        close(
            shownPanes.filter { $0.workspaceID == workspace.id && $0.remoteID == remoteWorkspaceID }
                + reservedPanes(in: workspace).filter { $0.remoteID == remoteWorkspaceID || $0.remoteID == nil },
            hostClosedThem: true
        )
        forgetView(in: workspace)
    }

    /// What is left in the workspace belongs to the user. It isn't a view any more, even if a tab of the host gets
    /// there later.
    private func forgetView(in workspace: Workspace) {
        guard let viewed = workspace.cloudBindingState.viewedHostWorkspace,
              viewed.hostID == machine.pairedHostID?.hex else { return }
        workspace.cloudBindingState.viewedHostWorkspace = nil
    }

    private typealias Pane = (panelID: UUID, workspaceID: UUID, remoteID: String?)

    /// The panes in the catalog. Restored ones wait there until the host is connected.
    private var shownPanes: [Pane] {
        catalog.projections.union(catalog.pendingRestoredProjections.projections)
            .filter { $0.resource.machine == machine }
            .map { ($0.panelID, $0.workspaceID, $0.remoteWorkspaceID) }
    }

    /// Panes whose terminal the host was still creating. They aren't in the catalog yet.
    private func reservedPanes(in workspace: Workspace) -> [Pane] {
        workspace.cloudPendingCreations.values.filter { $0.machine == machine }
            .map { ($0.panelID, workspace.id, $0.remoteWorkspaceID) }
    }

    private func close(_ all: [Pane], hostClosedThem: Bool) {
        // One that is in the catalog can still be reserved too. The second time, it could look like the last pane.
        var seen: Set<UUID> = []
        let panes = all.filter { seen.insert($0.panelID).inserted }
        // The ones in a Dock first. What is in the Dock then is not the host's.
        let byPlace = Dictionary(grouping: panes) { DockSplitStore.liveStore(containingPanel: $0.panelID) != nil }
        for pane in byPlace[true] ?? [] {
            SurfacePaneFactory.close(panelID: pane.panelID, in: pane.workspaceID)
        }
        for pane in byPlace[false] ?? [] {
            guard let workspace = Workspace.liveWorkspace(id: pane.workspaceID) else {
                // The catalog can be behind about where the pane is. This looks for the pane itself.
                SurfacePaneFactory.closeExited(panelID: pane.panelID, in: pane.workspaceID)
                continue
            }
            guard workspace.panels[pane.panelID] != nil else { continue }
            let isLast = workspace.panels.count <= 1, staysForDock = isLast && hasDockTabs(thatCloseWith: workspace)
            if isLast, !staysForDock, hostClosedThem, workspace.owningTabManager?
                .closeWorkspaceNonInteractively(workspace, recordHistory: false, allowPinned: true) == true { continue }
            if staysForDock || hostClosedThem {
                // If it was the last one, the workspace gets a shell in its place.
                catalog.withProjectionEndReason(for: [pane.panelID], reason: .replaced) {
                    _ = workspace.closePanel(pane.panelID, force: true)
                }
            } else {
                SurfacePaneFactory.closeExited(panelID: pane.panelID, in: pane.workspaceID)
            }
        }
    }

    /// Whether tabs in a Dock would close together with this workspace. A window closes with its last one.
    private func hasDockTabs(thatCloseWith workspace: Workspace) -> Bool {
        if workspace._dockSplit?.panels.isEmpty == false { return true }
        guard let manager = workspace.owningTabManager, manager.tabs.count == 1 else { return false }
        return AppDelegate.shared?.existingWindowDock(for: manager)?.panels.isEmpty == false
    }
}
