import Foundation

extension SessionWorkspaceSnapshot {
    /// Whether restoring this workspace brought its tabs back.
    ///
    /// - Parameter panelIds: What the restore returned: new tab ids by saved id.
    func cameBack(withPanelIds panelIds: [UUID: UUID]) -> Bool {
        // A workspace can be saved without tabs, because some kinds are never saved.
        panels.isEmpty || !panelIds.isEmpty
    }
}
