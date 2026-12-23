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
        let viewed = SavedWorkspaceGroupViewedClaudeSessions(
            terminals: (workspace.panels + (workspace.dock?.panels ?? [])).compactMap(\.terminal)
        )
        var prepared = workspace
        prepared.holdsAgentsAsleepUntilShown = true
        prepared.panels = workspace.panels.map { prepare($0, viewed: viewed) }
        if let dockPanels = workspace.dock?.panels {
            prepared.dock?.panels = dockPanels.map { prepare($0, viewed: viewed) }
        }
        return prepared
    }

    private func prepare(
        _ panel: SessionPanelSnapshot,
        viewed: SavedWorkspaceGroupViewedClaudeSessions
    ) -> SessionPanelSnapshot {
        guard let terminal = panel.terminal else { return panel }
        var prepared = panel
        prepared.terminal = prepare(terminal, viewed: viewed)
        return prepared
    }

    private func prepare(
        _ terminal: SessionTerminalPanelSnapshot,
        viewed: SavedWorkspaceGroupViewedClaudeSessions
    ) -> SessionTerminalPanelSnapshot {
        // This reattaches to a session that is still alive somewhere else.
        // Marking it asleep would resume it as a second writer.
        guard terminal.tmuxStartCommand == nil else { return terminal }
        // Restore reattaches a viewer while Claude still runs the session. If
        // it does not, these values stop restore from resuming the session.
        guard terminal.claudeBackgroundViewer == nil else { return shell(terminal) }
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
              !viewed.contains(agent),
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
