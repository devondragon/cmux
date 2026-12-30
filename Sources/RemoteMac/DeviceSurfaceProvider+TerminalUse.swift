import CmuxSurfaceCatalogModel
import Foundation

/// Fork: notices when the user uses a paired Mac's terminal here, because only then it gets this Mac's size.
extension DeviceSurfaceProvider {
    /// - Parameter isInUse: Whether the user uses it already.
    func watchUse(of panelID: UUID, in workspaceID: UUID, isInUse: Bool) {
        guard preferredSizingPolicy != nil,
              let panel = Workspace.liveWorkspace(id: workspaceID)?.terminalPanel(for: panelID) else { return }
        if isInUse { sessions[panelID]?.userDidUse() }
        panel.onTerminalFocus = { [weak self, weak panel] in
            // macOS also gives the focus to a terminal in an app that nobody is looking at.
            if let self, let panel, isAppActive() { userDidUse(panel) }
        }
        panel.onManualMirrorExplicitInput = { [weak self, weak panel] in
            if let self, let panel { userDidUse(panel) }
        }
    }

    /// The user sees the other panes on screen in this workspace too, so they get the size of their panes with it.
    private func userDidUse(_ panel: TerminalPanel) {
        sessions[panel.id]?.userDidUse()
        for case let other as TerminalPanel in Workspace.liveWorkspace(id: panel.workspaceId)?.panels.values.map(\.self) ?? []
        where other.surface.isRendererPortalVisible {
            sessions[other.id]?.userDidUse()
        }
    }
}
