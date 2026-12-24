import CmuxFoundation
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

    /// The tabs whose terminal is not running, including those in the Dock.
    var savedGroupTabsNotRunning: Set<SavedWorkspaceGroupTab> {
        Set([(false, panels), (true, _dockSplit?.panels ?? [:])].flatMap { isInDock, panels in
            panels.compactMap { id, panel in
                guard let terminal = panel as? TerminalPanel, !terminal.surface.hasLiveSurface else { return nil }
                return SavedWorkspaceGroupTab(workspaceStableId: stableId, isInDock: isInDock, panelId: id)
            }
        })
    }

    /// The tabs whose work closing this workspace would interrupt, in pane order
    /// and then Dock order.
    ///
    /// - Parameters:
    ///   - agentIndex: Supplies the recorded state of an agent that the app knows
    ///     nothing or only `unknown` about, if the record is about the process
    ///     that runs in the tab now. Load it for the decision, or pass `nil`: a
    ///     cached index can be older than the agent.
    ///   - callerPanelId: The terminal whose own command asked for the close, if
    ///     any. It is left out unless it has a tracked agent, which is then mid-task.
    func savedGroupBusyTabs(
        agentIndex: RestorableAgentSessionIndex?, callerPanelId: UUID?
    ) -> [SavedWorkspaceGroupCloseReview.Item] {
        let rule = SavedWorkspaceGroupBusyRule()
        var busy = sidebarOrderedPanelIds().filter { panelId in
            let agent = agentRuntimeState(forPanelId: panelId)
            let hasTrackedAgent = agent != nil
            if panelId == callerPanelId, !hasTrackedAgent, terminalPanel(for: panelId) != nil { return false }
            let recordedState = agentIndex?.entry(workspaceId: id, panelId: panelId)?.savedGroupLifecycle(
                of: agent?.agentPIDProcessIdentities
            )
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
            let agent = dock.agentRuntimeByPanelId[panel.id]
            let hasTrackedAgent = agent != nil
            if panel.id == callerPanelId, !hasTrackedAgent, terminal != nil { continue }
            let warnsOnClose = dock.dockPanelNeedsConfirmClose(panel)
            let recordedState = agentIndex?.entry(workspaceId: dock.workspaceId, panelId: panel.id)?
                .savedGroupLifecycle(of: agent?.agentPIDProcessIdentities)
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

private extension RestorableAgentSessionIndex.Entry {
    /// The recorded state, or `nil` unless the record is about these processes.
    ///
    /// A tab can start another agent before its old record is replaced, and an
    /// idle record must not speak for the new one.
    func savedGroupLifecycle(
        of trackedProcesses: [String: AgentPIDProcessIdentity]?
    ) -> AgentHibernationLifecycleState? {
        let tracked = Set((trackedProcesses ?? [:]).values)
        guard !tracked.isEmpty, tracked.isSubset(of: agentProcessIdentities.values) else { return nil }
        return lifecycle
    }
}
