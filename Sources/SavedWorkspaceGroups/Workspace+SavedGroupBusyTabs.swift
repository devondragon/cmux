import CmuxWorkspaces
import Foundation

extension Workspace {
    /// Whether a saved group can hold this workspace. Closing an SSH or Cloud
    /// workspace ends its remote session, so a saved copy could not reattach.
    /// A Cloud workspace can have only a machine binding, without a remote connection.
    var canBeSavedWithGroup: Bool {
        isRestorableInSessionSnapshot && !isRemoteWorkspace && cloudVMBinding == nil
    }

    /// Every tab in this workspace, including its Dock.
    var savedGroupPanelIds: Set<UUID> {
        Set(panels.keys).union(_dockSplit.map { Array($0.panels.keys) } ?? [])
    }

    /// The tabs whose work closing this workspace would interrupt, in pane order
    /// and then Dock order.
    ///
    /// - Parameters:
    ///   - agentIndex: Supplies the recorded state of an agent that the app knows
    ///     nothing or only `unknown` about. Load it for the decision: a cached
    ///     index can be older than the agent.
    ///   - callerPanelId: The terminal whose own command asked for the close, if
    ///     any. It is left out unless it has a tracked agent, which is then mid-task.
    func savedGroupBusyTabs(
        agentIndex: RestorableAgentSessionIndex?, callerPanelId: UUID?
    ) -> [SavedWorkspaceGroupCloseReview.Item] {
        let rule = SavedWorkspaceGroupBusyRule()
        var busy = sidebarOrderedPanelIds().filter { panelId in
            let hasTrackedAgent = agentRuntimeState(forPanelId: panelId) != nil
            if panelId == callerPanelId, !hasTrackedAgent, terminalPanel(for: panelId) != nil { return false }
            let recordedState = agentIndex?.lifecycle(workspaceId: id, panelId: panelId)
            return rule.isBusy(
                shellIsAtPrompt: panelShellActivityStates[panelId] == .promptIdle,
                isAsleep: terminalPanel(for: panelId)?.isAgentHibernated == true,
                agentState: hasTrackedAgent
                    ? agentHibernationLifecycleState(panelId: panelId, fallback: recordedState) : nil,
                recordedAgentState: recordedState,
                warnsOnClose: panelNeedsConfirmClose(panelId: panelId)
            )
        }.map { busyItem(panelId: $0, title: panelTitle(panelId: $0)) }

        guard let dock = _dockSplit else { return busy }
        for tabId in dock.bonsplitController.allTabIds {
            guard let panel = dock.panel(for: tabId) else { continue }
            let terminal = panel as? TerminalPanel
            let hasTrackedAgent = dock.agentRuntimeByPanelId[panel.id] != nil
            if panel.id == callerPanelId, !hasTrackedAgent, terminal != nil { continue }
            let warnsOnClose = dock.dockPanelNeedsConfirmClose(panel)
            let recordedState = agentIndex?.lifecycle(workspaceId: dock.workspaceId, panelId: panel.id)
            let isBusy = rule.isBusy(
                // A Dock terminal starts out marked as at its prompt, and stays
                // so without shell integration, so the terminal must agree.
                shellIsAtPrompt: terminal?.shellActivity.state == .promptIdle && !warnsOnClose,
                isAsleep: terminal?.isAgentHibernated == true,
                agentState: hasTrackedAgent
                    ? dock.agentHibernationLifecycleState(panelId: panel.id, fallback: recordedState) : nil,
                recordedAgentState: recordedState,
                warnsOnClose: warnsOnClose
            )
            if isBusy {
                busy.append(busyItem(panelId: panel.id, title: panel.displayTitle))
            }
        }
        return busy
    }

    private func busyItem(panelId: UUID, title: String?) -> SavedWorkspaceGroupCloseReview.Item {
        SavedWorkspaceGroupCloseReview.Item(
            workspaceId: id,
            panelId: panelId,
            workspaceTitle: self.title,
            tabTitle: CloseOtherTabsConfirmationPrompt.displayTitle(title)
        )
    }
}
