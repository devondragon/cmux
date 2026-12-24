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
        // `panels` holds the tabs of every split. The Dock keeps its own.
        SavedWorkspaceSummary(name: Self.nonBlank(customTitle) ?? automaticTitle, tabCount: panels.count)
    }

    /// The title of a workspace that was not renamed.
    ///
    /// Terminal titles are cleaned, as in `Workspace.applyProcessTitle`. A title
    /// that came from a renamed tab or from a tab that is not a terminal is kept
    /// as it is, as in `Workspace.applyFocusedPanelTitle`. If the saved title
    /// can't be shown, the focused tab's title stands in for it.
    private var automaticTitle: String? {
        let title = Self.nonBlank(processTitle)
        let tab = panels.first { $0.id == focusedPanelId }
        let renamedTab = Self.nonBlank(tab?.customTitle)
        let tabTitle = renamedTab ?? Self.nonBlank(tab?.title)
        let keepsTabTitle = renamedTab != nil || (tab.map { $0.type != .terminal } ?? false)
        if keepsTabTitle, title == tabTitle, let title { return title }
        return Self.cleaned(title) ?? (keepsTabTitle ? tabTitle : Self.cleaned(tabTitle))
    }

    private static func cleaned(_ title: String?) -> String? {
        nonBlank(title.flatMap { AutomaticTerminalTitle($0)?.value })
    }

    private static func nonBlank(_ title: String?) -> String? {
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return title?.isEmpty == false ? title : nil
    }
}
