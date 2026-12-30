import AppKit
import CmuxSurfaceCatalogModel
import Foundation

/// Fork: notices when the user uses a paired Mac's terminal here, because only then it gets this Mac's size.
///
/// Input always counts, and so does a click on the terminal, which is input too. The focus counts only in the key
/// window of the active app: AppKit gives it to a terminal in every window that comes on screen, and to the next one
/// when another workspace is selected there, also behind the window in use.
extension DeviceSurfaceProvider {
    /// - Parameter isInUse: Whether the user uses it already, whatever has the focus.
    func watchUse(of panelID: UUID, in workspaceID: UUID, isInUse: Bool) {
        guard preferredSizingPolicy != nil,
              let panel = Workspace.liveWorkspace(id: workspaceID)?.terminalPanel(for: panelID) else { return }
        if arrivals == nil { arrivals = RemoteMacWindowArrivals { [weak self] in self?.userDidArrive() } }
        if isInUse || panel.hostedView.isSurfaceViewFirstResponder() && isWhereTheUserIs(panel) {
            sessions[panelID]?.userDidUse()
        }
        panel.onTerminalFocus = { [weak self, weak panel] in
            if let self, let panel, isWhereTheUserIs(panel) { userDidUse(panel) }
        }
        panel.onManualMirrorExplicitInput = { [weak self, weak panel] in
            if let self, let panel { userDidUse(panel) }
        }
    }

    private func isWhereTheUserIs(_ panel: TerminalPanel) -> Bool {
        isAppActive() && panel.hostedView.window.map(isKeyWindow) == true
    }

    /// The user came to a window. Its terminal can have the focus already, so nothing else would say that they use
    /// it now. A click that brings a window to the front doesn't reach the terminal by default.
    private func userDidArrive() {
        guard isAppActive() else { return }
        for id in sessions.keys {
            guard let surface = GhosttyApp.terminalSurfaceRegistry.terminalSurface(id: id),
                  surface.hostedView.isSurfaceViewFirstResponder(),
                  let panel = Workspace.liveWorkspace(id: surface.tabId)?.terminalPanel(for: id),
                  isWhereTheUserIs(panel) else { continue }
            userDidUse(panel)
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
