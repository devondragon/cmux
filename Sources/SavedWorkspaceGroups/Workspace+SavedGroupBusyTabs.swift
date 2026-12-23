import CmuxWorkspaces
import Foundation

extension Workspace {
    /// Whether a saved group can hold this workspace. Closing an SSH or Cloud
    /// workspace ends its remote session, so a saved copy could not reattach.
    var canBeSavedWithGroup: Bool {
        isRestorableInSessionSnapshot && !isRemoteWorkspace
    }

    /// Titles of the tabs whose work closing this workspace would interrupt, in
    /// pane order and then Dock order.
    ///
    /// - Parameter agentIndex: Supplies the state of an agent that has not reported one to the app.
    func savedGroupBusyTabTitles(agentIndex: RestorableAgentSessionIndex?) -> [String] {
        let rule = SavedWorkspaceGroupBusyRule()
        var titles = sidebarOrderedPanelIds().filter { panelId in
            let hasTrackedAgent = agentRuntimeState(forPanelId: panelId) != nil
            return rule.isBusy(
                shellIsAtPrompt: panelShellActivityStates[panelId] == .promptIdle,
                isAsleep: terminalPanel(for: panelId)?.isAgentHibernated == true,
                agentState: hasTrackedAgent ? agentHibernationLifecycleState(
                    panelId: panelId,
                    fallback: agentIndex?.lifecycle(workspaceId: id, panelId: panelId)
                ) : nil,
                warnsOnClose: panelNeedsConfirmClose(panelId: panelId)
            )
        }.map { CloseOtherTabsConfirmationPrompt.displayTitle(panelTitle(panelId: $0)) }

        guard let dock = _dockSplit else { return titles }
        for tabId in dock.bonsplitController.allTabIds {
            guard let panel = dock.panel(for: tabId) else { continue }
            let terminal = panel as? TerminalPanel
            let hasTrackedAgent = dock.agentRuntimeByPanelId[panel.id] != nil
            let warnsOnClose = dock.dockPanelNeedsConfirmClose(panel)
            let isBusy = rule.isBusy(
                // A Dock terminal starts out marked as at its prompt, and stays
                // so without shell integration, so the terminal must agree.
                shellIsAtPrompt: terminal?.shellActivity.state == .promptIdle && !warnsOnClose,
                isAsleep: terminal?.isAgentHibernated == true,
                agentState: hasTrackedAgent ? dock.agentHibernationLifecycleState(
                    panelId: panel.id,
                    fallback: agentIndex?.lifecycle(workspaceId: dock.workspaceId, panelId: panel.id)
                ) : nil,
                warnsOnClose: warnsOnClose
            )
            if isBusy {
                titles.append(CloseOtherTabsConfirmationPrompt.displayTitle(panel.displayTitle))
            }
        }
        return titles
    }
}
