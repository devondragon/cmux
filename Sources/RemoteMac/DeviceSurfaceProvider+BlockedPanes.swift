import CmuxSurfaceCatalogModel
import Foundation

/// Fork: panes that say why they don't show their terminal.
extension DeviceSurfaceProvider {
    /// Shows the reason in every mirrored pane while the link has given up, and removes it afterward.
    ///
    /// Restored panes that wait for a Mac of the account are included. Those of a paired Mac hear from
    /// ``RemoteMacHosts``, which also knows about Macs that have no link.
    func showWhyTheLinkGaveUp() {
        for session in sessions.values { session.attachment.setBlockedReason(blockedReason) }
        guard machine.pairedHostID == nil else { return }
        for pane in catalog.pendingRestoredProjections.projections where pane.resource.machine == machine {
            guard let status = Workspace.liveWorkspace(id: pane.workspaceID)?.terminalPanel(for: pane.panelID)?
                .deviceAttachment else { continue }
            showWhyItWaits(pane, in: status)
        }
    }

    /// Shows in a restored pane why it isn't filled in, when waiting won't help.
    ///
    /// - Returns: Whether there is such a reason.
    @discardableResult
    func showWhyItWaits(_ pane: SurfaceProjection, in status: DeviceTerminalAttachmentStatus) -> Bool {
        // The list of terminals counts only once it has arrived.
        let isClosed = link.isConnected && link.mirror.workspaces.hasState && catalog.resources[pane.resource] == nil
        let reason = isClosed
            ? String(
                localized: "devices.terminal.closed.detail",
                defaultValue: "This terminal is no longer open on the other Mac."
            )
            : blockedReason
        status.setBlockedReason(reason, isTerminalClosed: isClosed)
        return reason != nil
    }

    private var blockedReason: String? {
        if case .blocked(let failure) = link.phase { failure.message } else { nil }
    }
}
