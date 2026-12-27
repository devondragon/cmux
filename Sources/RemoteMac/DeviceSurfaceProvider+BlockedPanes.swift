import CmuxSurfaceCatalogModel
import Foundation

/// Fork: panes that say why their Mac won't reconnect.
extension DeviceSurfaceProvider {
    /// Shows the reason in every pane of this Mac while the link has given up, and removes it afterward.
    ///
    /// That includes restored panes that still wait for their first connection.
    func showWhyTheLinkGaveUp() {
        let reason: String? = if case .blocked(let failure) = link.phase { failure.message } else { nil }
        for session in sessions.values { session.attachment.setBlockedReason(reason) }
        for pane in catalog.pendingRestoredProjections.projections where pane.resource.machine == machine {
            Workspace.liveWorkspace(id: pane.workspaceID)?.terminalPanel(for: pane.panelID)?
                .deviceAttachment?.setBlockedReason(reason)
        }
    }
}
