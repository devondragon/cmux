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
        close(shownPanes + workspaces.flatMap { reservedPanes(in: $0) }, evenIfPinned: false)
    }

    /// Closes the panes of one of the host's workspaces here, and the workspace here if that leaves it empty.
    func close(_ remoteWorkspaceID: String, in workspace: Workspace) {
        close(
            shownPanes.filter { $0.workspaceID == workspace.id && $0.remoteID == remoteWorkspaceID }
                + reservedPanes(in: workspace).filter { $0.remoteID == remoteWorkspaceID || $0.remoteID == nil },
            evenIfPinned: true
        )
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

    private func close(_ panes: [Pane], evenIfPinned: Bool) {
        // The ones in a Dock first. What is in the Dock then is not the host's.
        let byPlace = Dictionary(grouping: panes) { DockSplitStore.liveStore(containingPanel: $0.panelID) != nil }
        for pane in byPlace[true] ?? [] {
            SurfacePaneFactory.close(panelID: pane.panelID, in: pane.workspaceID)
        }
        for pane in byPlace[false] ?? [] {
            if let workspace = Workspace.liveWorkspace(id: pane.workspaceID), workspace.panels.count <= 1 {
                if hasDockTabs(thatCloseWith: workspace) {
                    // The workspace stays because of them, with a shell in place of the pane.
                    catalog.withProjectionEndReason(for: [pane.panelID], reason: .replaced) {
                        _ = workspace.closePanel(pane.panelID, force: true)
                    }
                    continue
                }
                if evenIfPinned, workspace.owningTabManager?
                    .closeWorkspaceNonInteractively(workspace, allowPinned: true) == true { continue }
            }
            SurfacePaneFactory.closeExited(panelID: pane.panelID, in: pane.workspaceID)
        }
    }

    /// Whether tabs in a Dock would close together with this workspace. A window closes with its last one.
    private func hasDockTabs(thatCloseWith workspace: Workspace) -> Bool {
        if workspace._dockSplit?.panels.isEmpty == false { return true }
        guard let manager = workspace.owningTabManager, manager.tabs.count == 1 else { return false }
        return AppDelegate.shared?.existingWindowDock(for: manager)?.panels.isEmpty == false
    }
}
