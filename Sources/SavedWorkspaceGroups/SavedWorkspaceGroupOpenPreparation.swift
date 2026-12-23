import Foundation

/// Rewrites a saved workspace so that opening it starts no agent.
///
/// Saved groups store their snapshot unchanged. This runs on the copy being
/// opened, so the current auto-resume setting decides what happens to agents,
/// not the one that was active when the group was closed.
struct SavedWorkspaceGroupOpenPreparation: Sendable {
    /// Whether `terminal.autoResumeAgentSessions` is on.
    let autoResumesAgents: Bool
    /// The time recorded on agents that were running when the group was closed.
    let now: Date

    /// Returns `workspace` with every agent, in its panes and in its Dock,
    /// either asleep or left as a shell to resume by hand.
    func prepare(_ workspace: SessionWorkspaceSnapshot) -> SessionWorkspaceSnapshot {
        var prepared = workspace
        prepared.holdsAgentsAsleepUntilShown = true
        prepared.panels = workspace.panels.map(prepare)
        if let dockPanels = workspace.dock?.panels {
            prepared.dock?.panels = dockPanels.map(prepare)
        }
        return prepared
    }

    private func prepare(_ panel: SessionPanelSnapshot) -> SessionPanelSnapshot {
        guard let terminal = panel.terminal else { return panel }
        var prepared = panel
        prepared.terminal = prepare(terminal)
        return prepared
    }

    private func prepare(_ terminal: SessionTerminalPanelSnapshot) -> SessionTerminalPanelSnapshot {
        // These reattach to a session that is still alive somewhere else.
        // Marking one asleep would resume it as a second writer.
        guard terminal.tmuxStartCommand == nil, terminal.claudeBackgroundViewer == nil else {
            return terminal
        }
        guard let agent = Workspace.restorableAgentForSessionRestore(
            terminal.agent,
            resumeBinding: terminal.resumeBinding
        ) else {
            let hasAgentBinding = terminal.resumeBinding?.isAgentHookBinding == true ||
                terminal.managedAgentResumeBinding?.isAgentHookBinding == true
            // The sleeping state needs an agent snapshot, so a binding alone
            // becomes a shell.
            return hasAgentBinding ? shell(terminal) : terminal
        }
        guard autoResumesAgents,
              agent.resumeCommand != nil,
              agent.hibernationLaunchFidelityProblem == nil,
              terminal.hibernation != nil || terminal.wasAgentRunning != false else {
            return shell(terminal)
        }
        return asleep(terminal)
    }

    private func asleep(_ terminal: SessionTerminalPanelSnapshot) -> SessionTerminalPanelSnapshot {
        var asleep = terminal
        asleep.hibernation = terminal.hibernation ?? SessionAgentHibernationSnapshot(
            hibernatedAt: now.timeIntervalSince1970,
            lastActivityAt: now.timeIntervalSince1970
        )
        return asleep
    }

    /// Keeps the agent available to resume by hand, but stops restore from
    /// starting it. Clearing `autoResume` matters for a Claude session that
    /// ended normally, which restore can otherwise resume even though it was
    /// not running.
    private func shell(_ terminal: SessionTerminalPanelSnapshot) -> SessionTerminalPanelSnapshot {
        var shell = terminal
        shell.hibernation = nil
        shell.wasAgentRunning = false
        if shell.resumeBinding?.isAgentHookBinding == true {
            shell.resumeBinding?.autoResume = false
        }
        if shell.managedAgentResumeBinding?.isAgentHookBinding == true {
            shell.managedAgentResumeBinding?.autoResume = false
        }
        return shell
    }
}
