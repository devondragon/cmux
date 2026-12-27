import CmuxSurfaceCatalogModel
import Foundation

/// Fork: panes that wait for another Mac.
extension SurfaceCatalog {
    /// Shows a notice in each restored or reopened pane of another Mac that isn't filled in.
    ///
    /// Such a pane is pending until its Mac lists the terminal. If an earlier list has it already,
    /// the pane is among the projections right away, also while the Mac is away.
    ///
    /// - Parameter notice: What to show for a pane, or nil to leave it alone. Leave out the panes that
    ///   have a mirror session, because the session knows better.
    func showInWaitingPanes(_ notice: (SurfaceProjection) -> DeviceWaitingPaneNotice?) {
        for pane in projections.union(pendingRestoredProjections.projections) where pane.resource.machine.isDevice {
            guard let notice = notice(pane) else { continue }
            Workspace.liveWorkspace(id: pane.workspaceID)?.terminalPanel(for: pane.panelID)?
                .deviceAttachment?.show(notice)
        }
    }
}
