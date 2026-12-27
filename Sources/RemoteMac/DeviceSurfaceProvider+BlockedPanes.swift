import CmuxSurfaceCatalogModel
import Foundation

/// Fork: panes that say why they don't show their terminal.
extension DeviceSurfaceProvider {
    /// Tells every pane of this Mac how the link is doing. Call it after each change of the link.
    func showLinkInPanes() {
        let reason: String? = if case .blocked(let failure) = link.phase { failure.message } else { nil }
        for session in sessions.values { session.attachment.setBlockedReason(reason) }
        catalog.showInWaitingPanes { pane in
            guard pane.resource.machine == machine, sessions[pane.panelID] == nil else { return nil }
            return DeviceWaitingPaneNotice(
                phase: link.phase, list: link.terminalList, isListed: catalog.resources[pane.resource] != nil
            )
        }
    }
}
