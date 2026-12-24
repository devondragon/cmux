import CmuxTerminalCore
import CmuxWorkspaces
import Foundation

extension SessionWorkspaceSnapshot {
    /// Whether restoring this workspace brought its tabs back.
    ///
    /// - Parameter panelIds: What the restore returned: new tab ids by saved id.
    func cameBack(withPanelIds panelIds: [UUID: UUID]) -> Bool {
        // A workspace can be saved without tabs, because some kinds are never saved.
        panels.isEmpty || !panelIds.isEmpty
    }

    /// What the list of saved groups shows about this workspace.
    var savedGroupSummary: SavedWorkspaceSummary {
        // The same order and cleanup that give an open workspace its title.
        let titles = [customTitle, AutomaticTerminalTitle(processTitle)?.value]
        let name = titles.lazy
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        // `panels` holds the tabs of every split. The Dock keeps its own.
        return SavedWorkspaceSummary(name: name, tabCount: panels.count)
    }
}
